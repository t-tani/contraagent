import Contraagent.Dispatch.Flow.Frame

/-!
# A reader gives its task's rows and questions in order, and before its result

A task that declares rows or questions sends them one by one while it runs, and the driver gives
them to the flow code one at a time (`give`): a row or a question the poll found while the task ran,
in the order the poll found them (`kept`), or, before the task's result, each row and question the
result counts that was not given yet, in the order of the result's positions (`owed`). It records
each in the order given (`gave`), and `itemsOf` is the rows and the questions of one task in that
order. Flow code reads them through a reader.

`Reachable.reader_in_order`: what every reader gave is a first part of `itemsOf` of its task, so it
gave its task's rows and questions each once, in the order the driver gave them, from the first, and
no item that was not given. The rows of `itemsOf` are numbered from 0, in order, and so are its
questions (`Reachable.rows_numbered`, `Reachable.asks_numbered`), so the rows a reader gave are in
their numbers' order and so are its questions (`Reachable.numbers_in_order`,
`Reachable.asks_in_order`). This holds whatever the interleaving with other tasks' items and results,
and with other readers of the same task: none takes an item from another.

`give_kept_first` and `give_owed_in_order`: the driver gives a kept item before any result, the
first kept first; and of a result's items not given, it gives question `n` once `asks[n]` rows were
given, or no row is owed, and a row only while the next question's position is above the rows given.
`Reachable.kept_not_done`, `Reachable.give_done_rows_stay` and `give_result_after_rows`: no row or
question of a task is given after its result, and when `give` first gives a key's result, every row
and every question the result counts was given before it (`asked_before_result`).
`give_row_keeps_next`: while the next result's key has rows owed, `give` gives one of them and keeps
that result next.

`Reachable.ended_saw_all`: a reader that ended gave every item of its task that was given, and the
task's result was given. `Reachable.waiting_open`: a reader that waits is open, gave every item
given, and its key is open, so `closeStuck` never closes a flow call that waits for the items of a
task that runs (`Reachable.stuck_reads_nothing`). `nextItem_refused`: flow code reads a reader in
the flow call that created it; a read in another is refused and changes nothing.

`Reachable.answered_given`: every question that got an answer was found by the poll or given to the
flow code: flow code answers a question it was given, and the driver answers at once one the poll
found while nothing read its task's questions (`asked_unread`). `answer_refused`, `answer_taken`:
flow code answers a question once. Every call but `asked` and `answer` keeps the questions noted
answered, and those two only add to them (`give_answered`, `followUp_answered`, `asked_answered`,
`answer_answered`). `closeStuck_waits_for_open`: `closeStuck` closes no flow call while a task the
driver queued is still to give its result, as a task that waits for an answer is.

`Reachable.ids_distinct`: the readers' ids are 0, 1, … in the order flow code created them
(`Reachable.ids_numbered`), so `nextItem` acts on one reader.
-/

namespace Contraagent

/-- A reader that no longer waits. -/
abbrev Reader.unwaited (reader : Reader) : Reader := { reader with waiting := false }

/-- A reader that is closed. -/
abbrev Reader.shut (reader : Reader) : Reader := { reader with state := .closed, waiting := false }

namespace FlowDriverState

/-! ## The items of a task -/

/-- The items of a task in a record whose items given are those of `s` and then `more`. -/
theorem itemsOf_of_gave {s t : FlowDriverState} {more : List ArrivalItem} (gave : t.gave = s.gave ++ more) (key : Key) :
    t.itemsOf key = s.itemsOf key ++ more.filter (ArrivalItem.ofReader key) := by
  simp only [FlowDriverState.itemsOf, gave, List.filter_append]

/-- Items that are no row and no question add nothing to the items of a task. -/
theorem itemsOf_of_none {s t : FlowDriverState} {more : List ArrivalItem} (gave : t.gave = s.gave ++ more)
    (none : ∀ item ∈ more, item.row = none ∧ item.ask = none) (key : Key) : t.itemsOf key = s.itemsOf key := by
  rw [itemsOf_of_gave gave, List.filter_eq_nil_iff.mpr, List.append_nil]
  intro item mem
  simp [ArrivalItem.ofReader, (none item mem).1, (none item mem).2]

/-! ## What holds of each reader -/

/-- What holds of one reader in a record the driver reaches: what it gave is a first part of the
items of its task; while it waits, it is open, gave every item given, and its task's result was not
given; once it ended, it gave every item given and the task's result was given; and its task was
given to the queue, or its result was given. -/
structure ReaderAgree (s : FlowDriverState) (reader : Reader) : Prop where
  first : reader.taken <+: s.itemsOf reader.key
  waits : reader.waiting = true →
    reader.state = .«open» ∧ reader.taken.length = (s.itemsOf reader.key).length ∧ s.isDone reader.key = false
  ended : reader.state = .ended → reader.taken.length = (s.itemsOf reader.key).length ∧ s.isDone reader.key = true
  sent : reader.key ∈ s.queuedKeys ∨ s.isDone reader.key = true

/-- The readers of a record agree: each reader does (`ReaderAgree`), each item that waits to be
given is of a task whose result was not given, and the rows and the questions of each task given
are numbered from 0, in order. -/
structure ReadersAgree (s : FlowDriverState) : Prop where
  readers : ∀ reader ∈ s.readers, ReaderAgree s reader
  kept : ∀ entry ∈ s.kept, s.isDone entry.1 = false
  rows : ∀ key, (s.itemsOf key).filter (fun item => item.row.isSome)
    = (List.range (s.rowsGiven key)).map fun n => ({ key := key, row := some n } : ArrivalItem)
  asks : ∀ key, (s.itemsOf key).filter (fun item => item.ask.isSome) = (List.range (s.asksGivenOf key)).map (askItem key)

theorem ReaderAgree.unwaited {s : FlowDriverState} {r : Reader} (h : ReaderAgree s r) : ReaderAgree s r.unwaited :=
  ⟨h.first, (fun waits => nomatch waits), h.ended, h.sent⟩

theorem ReaderAgree.shut {s : FlowDriverState} {r : Reader} (h : ReaderAgree s r) : ReaderAgree s r.shut :=
  ⟨h.first, (fun waits => nomatch waits), (fun ended => nomatch ended), h.sent⟩

/-- `t` differs from `s` in nothing that the readers depend on: the same results, the same counts
of rows and of questions given, the same items of each task, no key queued less, the same items
waiting to be given, and each reader one of those of `s`, as it was, no longer waiting, or closed; and the same questions found by the poll and answered.
-/
structure Tame (s t : FlowDriverState) : Prop where
  done : t.done = s.done
  given : t.emittedGiven = s.emittedGiven
  asksGiven : t.asksGiven = s.asksGiven
  items : ∀ key, t.itemsOf key = s.itemsOf key
  queued : ∀ key ∈ s.queuedKeys, key ∈ t.queuedKeys
  kept : t.kept = s.kept
  readers : ∀ r ∈ t.readers, ∃ old ∈ s.readers, r = old ∨ r = old.unwaited ∨ r = old.shut
  asksTaken : t.asksTaken = s.asksTaken
  answered : t.answered = s.answered

theorem Tame.refl (s : FlowDriverState) : Tame s s :=
  ⟨rfl, rfl, rfl, fun _ => rfl, fun _ mem => mem, rfl, fun r mem => ⟨r, mem, Or.inl rfl⟩, rfl, rfl⟩

/-- A record that differs only in what the readers do not read. -/
theorem Tame.same {s t : FlowDriverState} (done : t.done = s.done) (given : t.emittedGiven = s.emittedGiven)
    (asksGiven : t.asksGiven = s.asksGiven) (gave : t.gave = s.gave) (queued : t.queuedKeys = s.queuedKeys)
    (kept : t.kept = s.kept) (readers : t.readers = s.readers) (asksTaken : t.asksTaken = s.asksTaken)
    (answered : t.answered = s.answered) : Tame s t :=
  ⟨done, given, asksGiven, fun key => by simp only [FlowDriverState.itemsOf, gave], fun _ mem => queued ▸ mem, kept,
    fun r mem => ⟨r, readers ▸ mem, Or.inl rfl⟩, asksTaken, answered⟩

/-- A wait for an outcome changes nothing the readers depend on. -/
theorem OutcomesOnly.tame {s t : FlowDriverState} (only : OutcomesOnly s t) : Tame s t := by
  rw [only]; exact Tame.same rfl rfl rfl rfl rfl rfl rfl rfl rfl

/-- Nor does a deadline flow code makes, or a notice it sends. -/
theorem CountsOnly.tame {s t : FlowDriverState} (only : CountsOnly s t) : Tame s t := by
  rw [only.1]; exact Tame.same rfl rfl rfl rfl rfl rfl rfl rfl rfl

theorem Tame.trans {s t u : FlowDriverState} (first : Tame s t) (second : Tame t u) : Tame s u := by
  refine ⟨second.done.trans first.done, second.given.trans first.given, second.asksGiven.trans first.asksGiven,
    fun key => (second.items key).trans (first.items key), fun key mem => second.queued key (first.queued key mem),
    second.kept.trans first.kept, ?_, second.asksTaken.trans first.asksTaken, second.answered.trans first.answered⟩
  intro r mem
  obtain ⟨middle, held, how⟩ := second.readers r mem
  obtain ⟨old, oldHeld, was⟩ := first.readers middle held
  refine ⟨old, oldHeld, ?_⟩
  rcases how with rfl | rfl | rfl <;> rcases was with rfl | rfl | rfl
  all_goals simp [Reader.unwaited, Reader.shut]

theorem Tame.rowsGiven {s t : FlowDriverState} (tame : Tame s t) (key : Key) : t.rowsGiven key = s.rowsGiven key := by
  simp [FlowDriverState.rowsGiven, tame.given]

theorem Tame.asksGivenOf {s t : FlowDriverState} (tame : Tame s t) (key : Key) : t.asksGivenOf key = s.asksGivenOf key := by
  simp [FlowDriverState.asksGivenOf, tame.asksGiven]

theorem Tame.isDone {s t : FlowDriverState} (tame : Tame s t) (key : Key) : t.isDone key = s.isDone key := by
  simp [FlowDriverState.isDone, tame.done]

/-- A reader agrees in a record whose results and items of each task are those of `s`, and that
queued every key `s` queued. -/
theorem ReaderAgree.move {s t : FlowDriverState} {r : Reader} (agree : ReaderAgree s r)
    (items : ∀ key, t.itemsOf key = s.itemsOf key) (done : ∀ key, t.isDone key = s.isDone key)
    (queued : ∀ key ∈ s.queuedKeys, key ∈ t.queuedKeys) : ReaderAgree t r :=
  ⟨(items r.key).symm ▸ agree.first,
    fun waits => by rw [items, done]; exact agree.waits waits,
    fun ended => by rw [items, done]; exact agree.ended ended,
    by rw [done]; exact agree.sent.imp (queued _) id⟩

/-- The readers agree in a record that differs in nothing they depend on. -/
theorem ReadersAgree.tame {s t : FlowDriverState} (h : ReadersAgree s) (tame : Tame s t) : ReadersAgree t := by
  have moved : ∀ r, ReaderAgree s r → ReaderAgree t r := fun _ agree => agree.move tame.items tame.isDone tame.queued
  refine ⟨?_, fun entry mem => by rw [tame.isDone]; exact h.kept entry (tame.kept ▸ mem),
    fun key => by rw [tame.items, tame.rowsGiven]; exact h.rows key,
    fun key => by rw [tame.items, tame.asksGivenOf]; exact h.asks key⟩
  intro r mem
  obtain ⟨old, held, how⟩ := tame.readers r mem
  have agree := h.readers old held
  rcases how with rfl | rfl | rfl
  · exact moved _ agree
  · exact moved _ agree.unwaited
  · exact moved _ agree.shut

/-- The readers agree once the poll numbered a question kept, or flow code answered one. -/
theorem ReadersAgree.asksOnly {s t : FlowDriverState} (h : ReadersAgree s) (only : AsksOnly s t) : ReadersAgree t := by
  rw [only]
  exact ⟨fun r mem => (h.readers r mem).move (fun _ => rfl) (fun _ => rfl) (fun _ mem => mem), h.kept, h.rows, h.asks⟩

/-- Readers that each are one of those of `s`, as it was or no longer waiting. -/
theorem unwaitReaders_tame (readers : List Reader) (affected : FlowCallPath → Bool) :
    ∀ r ∈ unwaitReaders readers affected, ∃ old ∈ readers, r = old ∨ r = old.unwaited ∨ r = old.shut := by
  intro r mem
  obtain ⟨old, held, rfl⟩ := List.mem_map.mp mem
  refine ⟨old, held, ?_⟩
  by_cases its : affected old.call = true
  · rw [ite_eq_left its]; exact Or.inr (Or.inl rfl)
  · rw [ite_eq_right its]; exact Or.inl rfl

theorem closeReadersOf_tame (readers : List Reader) (call : FlowCallPath) :
    ∀ r ∈ closeReadersOf readers call, ∃ old ∈ readers, r = old ∨ r = old.unwaited ∨ r = old.shut := by
  intro r mem
  obtain ⟨old, held, rfl⟩ := List.mem_map.mp mem
  refine ⟨old, held, ?_⟩
  by_cases its : (old.call == call && old.state == .«open») = true
  · rw [ite_eq_left its]; exact Or.inr (Or.inr rfl)
  · rw [ite_eq_right its]; exact Or.inl rfl

/-! ## The calls that leave the readers alone -/

theorem enqueue_tame (s : FlowDriverState) (key : Key) :
    Tame s (s.enqueue key) ∧ (key ∈ (s.enqueue key).queuedKeys ∨ (s.enqueue key).isDone key = true) := by
  rcases enqueue_cases s key with ⟨eq, known⟩ | ⟨_, _, _, eq⟩ | ⟨_, _, _, eq⟩ <;> rw [eq]
  · exact ⟨Tame.refl s, known⟩
  · exact ⟨⟨rfl, rfl, rfl, fun _ => rfl, fun _ mem => List.mem_append_left _ mem, rfl, fun r mem => ⟨r, mem, Or.inl rfl⟩, rfl, rfl⟩,
      Or.inl (List.mem_append_right _ List.mem_cons_self)⟩
  · exact ⟨⟨rfl, rfl, rfl, fun _ => rfl, fun _ mem => List.mem_append_left _ mem, rfl, fun r mem => ⟨r, mem, Or.inl rfl⟩, rfl, rfl⟩,
      Or.inl (List.mem_append_right _ List.mem_cons_self)⟩

theorem enqueue_readers (s : FlowDriverState) (key : Key) : (s.enqueue key).readers = s.readers := by
  rcases enqueue_cases s key with ⟨eq, _⟩ | ⟨_, _, _, eq⟩ | ⟨_, _, _, eq⟩ <;> rw [eq]

theorem setCall_tame (s : FlowDriverState) (path : FlowCallPath) (change : FlowCall → FlowCall) :
    Tame s (s.setCall path change) :=
  Tame.same rfl rfl rfl rfl rfl rfl rfl rfl rfl

theorem create_tame (s : FlowDriverState) (parent : Option FlowCallPath) : Tame s (s.create parent).1 := by
  cases parent <;> exact Tame.same rfl rfl rfl rfl rfl rfl rfl rfl rfl

theorem ownWaited_tame (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) :
    Tame s (s.ownWaited call key) := by
  unfold FlowDriverState.ownWaited
  cases call with
  | none => exact Tame.refl s
  | some path =>
    by_cases created : s.creators.any (·.1 == key) = true
    · simp only [created, ↓reduceIte]; exact Tame.same rfl rfl rfl rfl rfl rfl rfl rfl rfl
    · simp only [created, Bool.false_eq_true, ↓reduceIte]; exact Tame.refl s

theorem add_tame (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) (cancelUnawaited : Bool) :
    Tame s (s.add call key cancelUnawaited) := by
  have created : Tame s (s.created call key cancelUnawaited) := by
    unfold FlowDriverState.created
    cases call with
    | none => exact Tame.refl s
    | some path =>
      by_cases fresh : (cancelUnawaited && !s.isDone key && !s.creators.any (·.1 == key)) = true
      · simp only [fresh, ↓reduceIte]; exact Tame.same rfl rfl rfl rfl rfl rfl rfl rfl rfl
      · simp only [fresh, Bool.false_eq_true, ↓reduceIte]; exact Tame.refl s
  exact created.trans (enqueue_tame _ key).1

theorem wait_tame (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) : Tame s (s.wait call key).1 := by
  unfold FlowDriverState.wait
  have owned := ownWaited_tame s call key
  split
  · exact owned
  · have waits : Tame (s.ownWaited call key) ((s.ownWaited call key).waiting call key) := by
      unfold FlowDriverState.waiting
      cases call <;> exact Tame.same rfl rfl rfl rfl rfl rfl rfl rfl rfl
    exact owned.trans (waits.trans (enqueue_tame _ key).1)

theorem followUp_tame (replay : List (Key × Nat)) (s : FlowDriverState) (result : FlowResult) :
    Tame s (followUp replay s result) := by
  unfold FlowDriverState.followUp
  split <;> exact Tame.same rfl rfl rfl rfl rfl rfl rfl rfl rfl

theorem takeNext_tame (s : FlowDriverState) : Tame s s.takeNext := by
  unfold FlowDriverState.takeNext
  split <;> exact Tame.same rfl rfl rfl rfl rfl rfl rfl rfl rfl

theorem cancelled_tame (s : FlowDriverState) (call : FlowCallPath) : Tame s (s.cancelled call) :=
  ⟨rfl, rfl, rfl, fun _ => rfl, fun _ mem => mem, rfl, unwaitReaders_tame s.readers (· == call), rfl, rfl⟩

theorem started_tame (s : FlowDriverState) (key : Key) : Tame s (s.started key) :=
  Tame.same rfl rfl rfl rfl rfl rfl rfl rfl rfl

theorem cancelTask_tame (s : FlowDriverState) (key : Key) : Tame s (s.cancelTask key) := by
  rcases cancelTask_cases s key with ⟨_, eq⟩ | ⟨_, eq⟩ <;> rw [eq] <;> exact Tame.same rfl rfl rfl rfl rfl rfl rfl rfl rfl

theorem cancelUnwaited_tame (s : FlowDriverState) (key : Key) : Tame s (s.cancelUnwaited key) := by
  rcases cancelUnwaited_cases s key with eq | ⟨_, _, _, eq⟩ | ⟨_, _, _, eq⟩ <;> rw [eq]
  · exact Tame.refl s
  · exact Tame.same rfl rfl rfl rfl rfl rfl rfl rfl rfl
  · exact Tame.same rfl rfl rfl rfl rfl rfl rfl rfl rfl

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
          running := s.running - 1, readers := closeReadersOf s.readers call,
          arrivalsMade := closeArrivalsOf s.arrivalsMade call } :=
        ⟨rfl, rfl, rfl, fun _ => rfl, fun _ mem => mem, rfl, closeReadersOf_tame s.readers call, rfl, rfl⟩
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
  Tame.same rfl rfl rfl rfl rfl rfl rfl rfl rfl

theorem closeStuck_tame (s : FlowDriverState) (ready : Bool) : Tame s (s.closeStuck ready).1 := by
  unfold FlowDriverState.closeStuck
  split
  · exact Tame.refl s
  · exact ⟨rfl, rfl, rfl, fun _ => rfl, fun _ mem => mem, rfl,
      unwaitReaders_tame s.readers ((s.calls.filter (·.state == .running)).map (·.path)).contains, rfl, rfl⟩

theorem closeEach_tame (s : FlowDriverState) (paths : List FlowCallPath) :
    Tame s (paths.foldl (fun s path => s.endCall path .closed) s) := by
  induction paths generalizing s with
  | nil => exact Tame.refl s
  | cons path rest ih => exact (endCall_tame s path .closed).trans (ih _)

theorem endStuck_tame (s : FlowDriverState) (ready : Bool) : Tame s (s.endStuck ready) := by
  have cleared : Tame s { s with stuck := [] } := Tame.same rfl rfl rfl rfl rfl rfl rfl rfl rfl
  unfold FlowDriverState.endStuck
  split
  · exact cleared
  · exact cleared.trans (closeEach_tame _ _)

theorem cancelRest_tame (s : FlowDriverState) : Tame s s.cancelRest :=
  ⟨rfl, rfl, rfl, fun _ => rfl, fun _ mem => mem, rfl, unwaitReaders_tame s.readers fun _ => true, rfl, rfl⟩

theorem closeRest_tame (s : FlowDriverState) : Tame s s.closeRest :=
  closeEach_tame _ _

theorem decided_tame (s : FlowDriverState) (handles : List Nat) (known : List (Key × Nat)) :
    Tame s (s.decided handles known) := by
  refine ⟨rfl, rfl, rfl, itemsOf_of_none rfl ?_, fun _ mem => mem, rfl, fun r mem => ⟨r, mem, Or.inl rfl⟩, rfl, rfl⟩
  intro item mem
  obtain ⟨o, _, rfl⟩ := List.mem_map.mp (List.mem_filter.mp mem).1
  exact ⟨rfl, rfl⟩

theorem due_tame (s : FlowDriverState) (ds : List Deadline) (reading : Option Time) : Tame s (s.due ds reading) := by
  refine ⟨rfl, rfl, rfl, itemsOf_of_none rfl ?_, fun _ mem => mem, rfl, fun r mem => ⟨r, mem, Or.inl rfl⟩, rfl, rfl⟩
  intro item mem
  obtain ⟨d, _, rfl⟩ := List.mem_map.mp mem
  exact ⟨rfl, rfl⟩

theorem setArrivals_tame (s : FlowDriverState) (id : Nat) (change : Arrivals → Arrivals) :
    Tame s (s.setArrivals id change) :=
  Tame.same rfl rfl rfl rfl rfl rfl rfl rfl rfl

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
  · exact (Tame.same (s := s) (t := s.openArrivals call oracle marks found.arrivals) rfl rfl rfl rfl rfl rfl rfl rfl rfl).trans
      (addEach_tame _ _ _)

theorem Advanced.tame {s t : FlowDriverState} (step : Advanced s t) : Tame s t := by
  obtain ⟨_, _, rfl⟩ := step
  exact Tame.same rfl rfl rfl rfl rfl rfl rfl rfl rfl

theorem letGo_tame (s : FlowDriverState) (key : Key) : Tame s (s.letGo key) := by
  rcases letGo_cases s key with eq | ⟨_, _, eq⟩ <;> rw [eq]
  · exact Tame.refl s
  · exact cancelTask_tame s key

theorem letEach_tame (s : FlowDriverState) (keys : List Key) : Tame s (keys.foldl FlowDriverState.letGo s) := by
  induction keys generalizing s with
  | nil => exact Tame.refl s
  | cons key rest ih => exact (letGo_tame s key).trans (ih _)

theorem closeArrivals_tame (s : FlowDriverState) (id : Nat) : Tame s (s.closeArrivals id) := by
  rcases closeArrivals_cases s id with eq | ⟨a, _, _, eq⟩ <;> rw [eq]
  · exact Tame.refl s
  · exact (setArrivals_tame s _ _).trans (letEach_tame _ _)

/-! ## Rows and questions given -/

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

/-- A count of `key` raised by one, as `giveRow` and `giveAsk` raise theirs. -/
theorem lookup_bump (entries : List (Key × Nat)) (key other : Key) (count : Nat) :
    (((key, count + 1) :: entries.filter (·.1 != key)).lookup other).getD 0
      = if other = key then count + 1 else (entries.lookup other).getD 0 := by
  by_cases same : other = key
  · subst same; simp
  · have miss : (other == key) = false := by simpa using same
    simp only [List.lookup_cons, miss, same, ↓reduceIte]
    rw [lookup_filter_ne _ same]

/-- Giving a row of `key` gives one more row of `key`, and as many of every other key. -/
theorem rowsGiven_giveRow (s : FlowDriverState) (key other : Key) :
    (s.giveRow key).rowsGiven other = if other = key then s.rowsGiven key + 1 else s.rowsGiven other :=
  lookup_bump s.emittedGiven key other _

/-- Giving a question of `key` gives one more question of `key`, and as many of every other key. -/
theorem asksGivenOf_giveAsk (s : FlowDriverState) (key other : Key) :
    (s.giveAsk key).asksGivenOf other = if other = key then s.asksGivenOf key + 1 else s.asksGivenOf other :=
  lookup_bump s.asksGiven key other _

/-- The items of each task once `item`, a row or a question, is given after those of `s`. -/
theorem itemsOf_one {s t : FlowDriverState} {item : ArrivalItem} (gave : t.gave = s.gave ++ [item])
    (its : (item.row.isSome || item.ask.isSome) = true) (other : Key) :
    t.itemsOf other = if other = item.key then s.itemsOf other ++ [item] else s.itemsOf other := by
  rw [itemsOf_of_gave gave]
  by_cases same : other = item.key
  · subst same; simp [ArrivalItem.ofReader, its]
  · have miss : (item.key == other) = false := by simpa using Ne.symm same
    simp [ArrivalItem.ofReader, miss, same]

/-- What giving `item` of `key` to the readers of `key` that wait leaves of each reader agrees, while
the key's result was not given. -/
theorem ReaderAgree.fed {s t : FlowDriverState} {key : Key} {item : ArrivalItem} {r : Reader}
    (agree : ReaderAgree s r) (undone : s.isDone key = false)
    (items : ∀ other, t.itemsOf other = if other = key then s.itemsOf other ++ [item] else s.itemsOf other)
    (done : ∀ other, t.isDone other = s.isDone other) (queued : t.queuedKeys = s.queuedKeys) :
    ReaderAgree t (if r.key == key && r.state == .«open» && r.waiting && r.taken.length == (s.itemsOf key).length
      then { r with taken := r.taken ++ [item], waiting := false } else r) := by
  have sent : r.key ∈ t.queuedKeys ∨ t.isDone r.key = true := by rw [queued, done]; exact agree.sent
  by_cases takes : (r.key == key && r.state == .«open» && r.waiting && r.taken.length == (s.itemsOf key).length) = true
  · rw [ite_eq_left takes]
    simp only [Bool.and_eq_true, beq_iff_eq] at takes
    obtain ⟨⟨⟨its, opened⟩, _⟩, long⟩ := takes
    have whole : r.taken = s.itemsOf r.key := agree.first.eq_of_length (by rw [its]; exact long)
    refine ⟨?_, (fun waits => nomatch waits), fun ended => ?_, sent⟩
    · show r.taken ++ [item] <+: t.itemsOf r.key
      rw [items, its, ite_eq_left rfl, ← its, whole]
      exact List.prefix_refl _
    · have shut : r.state = .ended := ended
      rw [opened] at shut
      cases shut
  · rw [ite_eq_right takes]
    refine ⟨?_, fun waits => ?_, fun ended => ?_, sent⟩
    · rw [items]
      split
      · exact agree.first.trans (List.prefix_append _ _)
      · exact agree.first
    · obtain ⟨opened, long, fresh⟩ := agree.waits waits
      have other : r.key ≠ key := fun its => takes (by
        simp only [Bool.and_eq_true, beq_iff_eq]; exact ⟨⟨⟨its, opened⟩, waits⟩, its ▸ long⟩)
      rw [items, ite_eq_right other, done]
      exact ⟨opened, long, fresh⟩
    · obtain ⟨long, over⟩ := agree.ended ended
      have other : r.key ≠ key := fun its => by rw [its, undone] at over; cases over
      rw [items, ite_eq_right other, done]
      exact ⟨long, over⟩

/-- Giving a row of a key whose result was not given keeps the readers agreeing: a reader that
waited for an item of the key gets the row, and every other is as it was. -/
theorem ReadersAgree.giveRow {s : FlowDriverState} (h : ReadersAgree s) {key : Key} (undone : s.isDone key = false) :
    ReadersAgree (s.giveRow key) := by
  have items := itemsOf_one (s := s) (t := s.giveRow key) (item := { key := key, row := some (s.rowsGiven key) }) rfl rfl
  refine ⟨?_, fun entry mem => h.kept entry mem, fun other => ?_, fun other => ?_⟩
  · intro r mem
    obtain ⟨old, held, rfl⟩ := List.mem_map.mp mem
    exact (h.readers old held).fed undone items (fun _ => rfl) rfl
  · rw [items, rowsGiven_giveRow]
    by_cases same : other = key
    · subst same
      simp only [↓reduceIte, List.filter_append, h.rows, List.range_succ, List.map_append]
      simp
    · simp only [same, ↓reduceIte]; exact h.rows other
  · rw [items]
    show _ = (List.range (s.asksGivenOf other)).map (askItem other)
    split
    · simp only [List.filter_append, h.asks]; simp
    · exact h.asks other

/-- Giving a question of a key whose result was not given keeps the readers agreeing, as a row does. -/
theorem ReadersAgree.giveAsk {s : FlowDriverState} (h : ReadersAgree s) {key : Key} (undone : s.isDone key = false) :
    ReadersAgree (s.giveAsk key) := by
  have items : ∀ other, (s.giveAsk key).itemsOf other
      = if other = key then s.itemsOf other ++ [askItem key (s.asksGivenOf key)] else s.itemsOf other :=
    itemsOf_one (s := s) (t := s.giveAsk key) rfl rfl
  refine ⟨?_, fun entry mem => h.kept entry mem, fun other => ?_, fun other => ?_⟩
  · intro r mem
    obtain ⟨old, held, rfl⟩ := List.mem_map.mp mem
    exact (h.readers old held).fed undone items (fun _ => rfl) rfl
  · rw [items]
    show _ = (List.range (s.rowsGiven other)).map _
    split
    · simp only [List.filter_append, h.rows]; simp [askItem]
    · exact h.rows other
  · rw [items, asksGivenOf_giveAsk]
    by_cases same : other = key
    · subst same
      simp only [askItem, ↓reduceIte, List.filter_append, h.asks, List.range_succ, List.map_append]
      simp [askItem]
    · simp only [same, ↓reduceIte]; exact h.asks other

theorem ReadersAgree.giveItem {s : FlowDriverState} (h : ReadersAgree s) {key : Key} (undone : s.isDone key = false)
    (what : KeptItem) : ReadersAgree (s.giveItem key what) := by
  cases what
  · exact h.giveRow undone
  · exact h.giveAsk undone

/-- The flow code getting a result keeps the readers agreeing, when no item waits to be given: a
reader of the result's key that waited ends, having given every item given. -/
theorem ReadersAgree.got {s : FlowDriverState} (h : ReadersAgree s) (result : FlowResult)
    (kept : s.kept = []) : ReadersAgree (s.got result) := by
  unfold FlowDriverState.got
  by_cases duplicate : (result.stop == Stop.duplicateKey) = true
  · rw [ite_eq_left duplicate]
    exact h.tame (Tame.same rfl rfl rfl rfl rfl rfl rfl rfl rfl)
  · rw [ite_eq_right duplicate]
    have done : ∀ other, (s.done.filter (·.key != result.key) ++ [result]).any (·.key == other)
        = (s.isDone other || other == result.key) := fun other => any_done_got s.done result other
    have items : ∀ other, FlowDriverState.itemsOf { s with
        given := result.key :: s.given, waiters := s.waiters.filter (·.1 != result.key),
        done := s.done.filter (·.key != result.key) ++ [result], «open» := s.«open».filter (· != result.key),
        creators := s.creators.filter (·.1 != result.key),
        readers := s.readers.map fun reader =>
          if reader.key == result.key && reader.state == .«open» && reader.waiting then
            { reader with state := .ended, waiting := false }
          else reader,
        gave := s.gave ++ [{ key := result.key }], arrivalsMade := s.wake result.key } other = s.itemsOf other :=
      itemsOf_of_none rfl (fun item mem => by simp only [List.mem_singleton] at mem; subst mem; exact ⟨rfl, rfl⟩)
    refine ⟨?_, (fun other mem => by rw [kept] at mem; cases mem), (fun key => by rw [items]; exact h.rows key),
      (fun key => by rw [items]; exact h.asks key)⟩
    intro r mem
    obtain ⟨old, held, rfl⟩ := List.mem_map.mp mem
    have agree := h.readers old held
    by_cases ends : (old.key == result.key && old.state == .«open» && old.waiting) = true
    · rw [ite_eq_left ends]
      simp only [Bool.and_eq_true, beq_iff_eq] at ends
      obtain ⟨⟨its, _⟩, waits⟩ := ends
      obtain ⟨_, long, _⟩ := agree.waits waits
      refine ⟨by rw [items]; exact agree.first, (fun waits => nomatch waits), fun _ => ⟨by rw [items]; exact long, ?_⟩,
        Or.inr ?_⟩
      · show (s.done.filter (·.key != result.key) ++ [result]).any (·.key == old.key) = true
        rw [done, its]; simp
      · show (s.done.filter (·.key != result.key) ++ [result]).any (·.key == old.key) = true
        rw [done, its]; simp
    · rw [ite_eq_right ends]
      refine ⟨by rw [items]; exact agree.first, fun waits => ?_, fun ended => ?_, ?_⟩
      · obtain ⟨opened, long, fresh⟩ := agree.waits waits
        have other : (old.key == result.key) = false := by
          simpa [opened, waits] using ends
        refine ⟨opened, by rw [items]; exact long, ?_⟩
        show (s.done.filter (·.key != result.key) ++ [result]).any (·.key == old.key) = false
        rw [done, fresh, other]; rfl
      · obtain ⟨long, over⟩ := agree.ended ended
        refine ⟨by rw [items]; exact long, ?_⟩
        show (s.done.filter (·.key != result.key) ++ [result]).any (·.key == old.key) = true
        rw [done, over]; rfl
      · show old.key ∈ s.queuedKeys ∨ (s.done.filter (·.key != result.key) ++ [result]).any (·.key == old.key) = true
        rw [done]
        rcases agree.sent with queued | over
        · exact Or.inl queued
        · exact Or.inr (by rw [over]; rfl)

theorem ReadersAgree.give {s : FlowDriverState} (h : ReadersAgree s) : ReadersAgree s.give.1 := by
  rcases give_cases s with ⟨key, what, rest, kept, eq⟩ | ⟨_, _, eq⟩ | ⟨result, what, _, _, owes, eq⟩
      | ⟨result, kept, _, _, eq⟩ <;> rw [eq]
  · have taken : ReadersAgree ({ s with kept := rest } : FlowDriverState) :=
      ⟨fun r mem => (h.readers r mem).move (fun _ => rfl) (fun _ => rfl) (fun _ mem => mem),
        fun other mem => h.kept other (by rw [kept]; exact List.mem_cons_of_mem _ mem), h.rows, h.asks⟩
    exact taken.giveItem (h.kept (key, what) (by rw [kept]; exact List.mem_cons_self)) what
  · exact h
  · exact h.giveItem (owed_undone owes) what
  · exact (h.tame (takeNext_tame s)).got result (by rw [(takeNext_tame s).kept]; exact kept)

/-! ## The new calls -/

/-- The poll finding a row or a question keeps the readers agreeing. -/
theorem ReadersAgree.keep {s : FlowDriverState} (h : ReadersAgree s) (key : Key) (what : KeptItem) :
    ReadersAgree (s.keep key what) := by
  unfold FlowDriverState.keep
  by_cases over : s.isDone key = true
  · rw [ite_eq_left over]; exact h
  · rw [ite_eq_right over]
    refine ⟨fun r mem => (h.readers r mem).move (fun _ => rfl) (fun _ => rfl) (fun _ mem => mem),
      fun entry mem => ?_, h.rows, h.asks⟩
    show s.isDone entry.1 = false
    rcases List.mem_append.mp mem with old | new
    · exact h.kept entry old
    · simp only [List.mem_singleton] at new
      subst new
      simpa using over

theorem ReadersAgree.read {s : FlowDriverState} (h : ReadersAgree s) (call : FlowCallPath) (key : Key) :
    ReadersAgree (s.read call key).1 := by
  have agree := h.tame (ownWaited_tame s (some call) key)
  have queued := enqueue_tame
    { s.ownWaited (some call) key with
      readers := (s.ownWaited (some call) key).readers
        ++ [{ id := (s.ownWaited (some call) key).readerIds, key := key, call := call }],
      readerIds := (s.ownWaited (some call) key).readerIds + 1 } key
  have readers := enqueue_readers
    { s.ownWaited (some call) key with
      readers := (s.ownWaited (some call) key).readers
        ++ [{ id := (s.ownWaited (some call) key).readerIds, key := key, call := call }],
      readerIds := (s.ownWaited (some call) key).readerIds + 1 } key
  refine ⟨fun r mem => ?_, fun entry mem => ?_, fun other => ?_, fun other => ?_⟩
  · unfold FlowDriverState.read at mem ⊢
    rw [readers] at mem
    rcases List.mem_append.mp mem with old | new
    · exact (agree.readers r old).move queued.1.items queued.1.isDone queued.1.queued
    · simp only [List.mem_singleton] at new
      subst new
      exact ⟨List.nil_prefix, (fun waits => nomatch waits), (fun ended => nomatch ended), queued.2⟩
  · unfold FlowDriverState.read at mem ⊢
    rw [queued.1.isDone]
    exact agree.kept entry (queued.1.kept ▸ mem)
  · unfold FlowDriverState.read
    rw [queued.1.items, queued.1.rowsGiven]
    exact agree.rows other
  · unfold FlowDriverState.read
    rw [queued.1.items, queued.1.asksGivenOf]
    exact agree.asks other

/-- What asking a reader for its next item leaves of it agrees. -/
theorem ReaderAgree.next {s : FlowDriverState} {r : Reader} (agree : ReaderAgree s r) :
    ReaderAgree s (r.next (s.itemsOf r.key) (s.isDone r.key)).1 := by
  unfold Reader.next
  by_cases shut : (r.state != .«open») = true
  · rw [ite_eq_left shut]; exact agree
  · rw [ite_eq_right shut]
    have opened : r.state = .«open» := by simpa using shut
    obtain ⟨rest, whole⟩ := agree.first
    split
    · rename_i item found
      rw [← whole, List.getElem?_append_right (Nat.le_refl _), Nat.sub_self] at found
      cases rest with
      | nil => cases found
      | cons first tail =>
        simp only [List.getElem?_cons_zero, Option.some.injEq] at found
        subst found
        refine ⟨⟨tail, by rw [← whole]; simp⟩, (fun waits => nomatch waits), fun ended => ?_, agree.sent⟩
        have ended : r.state = .ended := ended
        rw [opened] at ended
        cases ended
    · rename_i found
      rw [← whole, List.getElem?_append_right (Nat.le_refl _), Nat.sub_self] at found
      have empty : rest = [] := by cases rest with | nil => rfl | cons _ _ => cases found
      have long : r.taken.length = (s.itemsOf r.key).length := by rw [← whole, empty, List.append_nil]
      by_cases over : s.isDone r.key = true
      · rw [ite_eq_left over]
        exact ⟨⟨rest, whole⟩, (fun waits => nomatch waits), fun _ => ⟨long, over⟩, agree.sent⟩
      · rw [ite_eq_right over]
        have undone : s.isDone r.key = false := by simpa using over
        refine ⟨⟨rest, whole⟩, fun _ => ⟨opened, long, undone⟩, fun ended => ?_, agree.sent⟩
        have ended : r.state = .ended := ended
        rw [opened] at ended
        cases ended

theorem ReadersAgree.nextItem {s : FlowDriverState} (h : ReadersAgree s) (call : FlowCallPath) (id : Nat) :
    ReadersAgree (s.nextItem call id).1 := by
  rcases nextItem_cases s call id with eq | eq <;> rw [eq]
  · exact h
  · refine ⟨?_, h.kept, h.rows, h.asks⟩
    intro r mem
    obtain ⟨old, held, rfl⟩ := List.mem_map.mp mem
    have agree := h.readers old held
    by_cases its : (old.id == id) = true
    · rw [ite_eq_left its]; exact agree.next.move (fun _ => rfl) (fun _ => rfl) (fun _ mem => mem)
    · rw [ite_eq_right its]; exact agree.move (fun _ => rfl) (fun _ => rfl) (fun _ mem => mem)

/-! ## Every record the driver reaches -/

theorem Reachable.readersAgree {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    ReadersAgree s := by
  induction h with
  | start => exact ⟨(fun _ mem => nomatch mem), (fun _ mem => nomatch mem), fun _ => rfl, fun _ => rfl⟩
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
  | read call key _ ih => exact ih.read call key
  | nextItem call id _ ih => exact ih.nextItem call id
  | arrivals call oracle marks sources _ ih => exact ih.tame (arrivals_tame _ call oracle marks sources)
  | addSource id source _ ih => exact ih.tame (addSource_tame _ id source)
  | nextArrival env call id _ ih => exact ih.tame (nextArrival_advanced _ env call id).tame
  | closeArrivals id _ ih => exact ih.tame (closeArrivals_tame _ id)
  | started key _ ih => exact ih.tame (started_tame _ key)
  | asked key _ ih => exact (ih.keep key .question).asksOnly (asked_only _ key)
  | answer key number _ ih => exact ih.asksOnly (answer_only _ key number)
  | notify call key _ ih => exact ih.tame (CountsOnly.tame (notify_only _ call key))
  | awaitOutcome call handle key known _ ih => exact ih.tame (OutcomesOnly.tame (awaitOutcome_only _ call handle key known))
  | decided handles known _ ih => exact ih.tame (decided_tame _ handles known)
  | deadline call time fresh _ ih => exact ih.tame (CountsOnly.tame (deadline_only _ call time fresh))
  | tick now _ ih => exact ih.tame (due_tame _ _ _)
  | dueRecorded _ ih => exact ih.tame (due_tame _ _ _)

/-! ## The items each reader gives -/

/-- What every reader gave is a first part of the rows and the questions of its task given to the
flow code, in the order the driver gave them: each once, from the first, and no item not given. -/
theorem Reachable.reader_in_order {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    ∀ reader ∈ s.readers, reader.taken <+: s.itemsOf reader.key :=
  fun reader mem => (h.readersAgree.readers reader mem).first

/-- The rows of a task given to the flow code are numbered from 0, in the order given. -/
theorem Reachable.rows_numbered {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) (key : Key) :
    (s.itemsOf key).filter (fun item => item.row.isSome)
      = (List.range (s.rowsGiven key)).map fun n => ({ key := key, row := some n } : ArrivalItem) :=
  h.readersAgree.rows key

/-- The questions of a task given to the flow code are numbered from 0, in the order given. -/
theorem Reachable.asks_numbered {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) (key : Key) :
    (s.itemsOf key).filter (fun item => item.ask.isSome) = (List.range (s.asksGivenOf key)).map (askItem key) :=
  h.readersAgree.asks key

/-- A first part of a list numbered from 0 is numbered from 0. -/
theorem prefix_range_map {α : Type} {l : List α} {m : Nat} {f : Nat → α} (first : l <+: (List.range m).map f) :
    l = (List.range l.length).map f ∧ l.length ≤ m := by
  have long : l.length ≤ m := by simpa using first.length_le
  refine ⟨?_, long⟩
  rw [List.prefix_iff_eq_take.mp first, ← List.map_take, List.take_range, Nat.min_eq_left (by simpa using long)]
  simp

/-- The rows every reader gave are those numbered from 0 to below a count, in their order, and no
more than were given to the flow code. -/
theorem Reachable.numbers_in_order {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    ∀ reader ∈ s.readers, ∃ n ≤ s.rowsGiven reader.key, reader.taken.filter (fun item => item.row.isSome)
      = (List.range n).map fun n => ({ key := reader.key, row := some n } : ArrivalItem) := by
  intro reader mem
  have first := (h.reader_in_order reader mem).filter (fun item : ArrivalItem => item.row.isSome)
  rw [h.rows_numbered] at first
  exact ⟨_, (prefix_range_map first).2, (prefix_range_map first).1⟩

/-- The questions every reader gave are those numbered from 0 to below a count, in their order, and
no more than were given to the flow code. -/
theorem Reachable.asks_in_order {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    ∀ reader ∈ s.readers, ∃ n ≤ s.asksGivenOf reader.key,
      reader.taken.filter (fun item => item.ask.isSome) = (List.range n).map (askItem reader.key) := by
  intro reader mem
  have first := (h.reader_in_order reader mem).filter (fun item : ArrivalItem => item.ask.isSome)
  rw [h.asks_numbered] at first
  exact ⟨_, (prefix_range_map first).2, (prefix_range_map first).1⟩

/-- A reader that ended gave every row and every question of its task given, and the task's result
was given. -/
theorem Reachable.ended_saw_all {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    ∀ reader ∈ s.readers, reader.state = .ended → reader.taken = s.itemsOf reader.key ∧ s.isDone reader.key = true := by
  intro reader mem ended
  have agree := h.readersAgree.readers reader mem
  exact ⟨agree.first.eq_of_length (agree.ended ended).1, (agree.ended ended).2⟩

/-- A reader that waits for an item is open, gave every item of its task given, and its key is open:
its task was given to the queue and its result was not given. -/
theorem Reachable.waiting_open {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    ∀ reader ∈ s.readers, reader.waiting = true →
      reader.state = .«open» ∧ reader.taken = s.itemsOf reader.key ∧ reader.key ∈ s.«open» := by
  intro reader mem waits
  have agree := h.readersAgree.readers reader mem
  obtain ⟨opened, long, undone⟩ := agree.waits waits
  have queued : reader.key ∈ s.queuedKeys := agree.sent.resolve_right (by rw [undone]; simp)
  refine ⟨opened, agree.first.eq_of_length long, ?_⟩
  rw [h.keys.opened, List.mem_filter]
  exact ⟨queued, by simp [undone]⟩

/-- When the driver closes the flow calls that nothing will answer, no row or question waits to be
given and no reader waits for an item: what it closes waits for something else, which no task
answers. -/
theorem Reachable.stuck_reads_nothing {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s)
    (ready : Bool) (closes : (s.closeStuck ready).2 = true) :
    s.kept = [] ∧ ∀ reader ∈ s.readers, reader.waiting = false := by
  obtain ⟨_, _, _, _, opened, kept, _⟩ := closeStuck_quiet closes
  refine ⟨kept, fun reader mem => ?_⟩
  cases waits : reader.waiting
  · rfl
  · have key := (h.waiting_open reader mem waits).2.2
    rw [opened] at key
    cases key

/-! ## Items in the order fed, and before their result -/

/-- A row or a question that waits to be given is of a task whose result was not given. -/
theorem Reachable.kept_not_done {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    ∀ entry ∈ s.kept, s.isDone entry.1 = false :=
  h.readersAgree.kept

/-- While a row or a question waits to be given, `give` gives the first of them, before any result. -/
theorem give_kept_first (s : FlowDriverState) {key : Key} {what : KeptItem} {rest : List (Key × KeptItem)}
    (kept : s.kept = (key, what) :: rest) : s.give = (({ s with kept := rest } : FlowDriverState).giveItem key what, some key) := by
  unfold FlowDriverState.give
  rw [kept]

/-- Of the items a result counts that were not given, `give` gives question `n`, the next, only once
the result's position of it is at most the rows given, or no row is owed; and a row only while rows
are owed and the next question's position is above the rows given. -/
theorem give_owed_in_order (s : FlowDriverState) (result : FlowResult) :
    (s.owed result = some .question → ∃ after, result.asks[s.asksGivenOf result.key]? = some after
        ∧ (after ≤ s.rowsGiven result.key ∨ result.emitted ≤ s.rowsGiven result.key))
      ∧ (s.owed result = some .row → s.rowsGiven result.key < result.emitted
        ∧ ∀ after, result.asks[s.asksGivenOf result.key]? = some after → s.rowsGiven result.key < after) := by
  unfold FlowDriverState.owed
  by_cases done : s.isDone result.key = true
  · simp [done]
  · simp only [done, Bool.false_eq_true, ↓reduceIte]
    cases found : result.asks[s.asksGivenOf result.key]? with
    | none =>
      simp only
      refine ⟨fun owes => ?_, fun owes => ⟨?_, fun _ none => nomatch none⟩⟩
      · split at owes <;> cases owes
      · split at owes
        · assumption
        · cases owes
    | some after =>
      simp only
      refine ⟨fun owes => ⟨after, rfl, ?_⟩, fun owes => ?_⟩
      · by_cases low : after ≤ s.rowsGiven result.key
        · exact Or.inl low
        · right
          simp only [low, ↓reduceIte] at owes
          split at owes
          · cases owes
          · omega
      · split at owes
        · cases owes
        · split at owes
          · exact ⟨by assumption, fun _ same => by cases same; omega⟩
          · cases owes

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

/-- Giving the flow code a result gives no row and no question. -/
theorem got_counts (s : FlowDriverState) (result : FlowResult) (key : Key) :
    (s.got result).rowsGiven key = s.rowsGiven key ∧ (s.got result).asksGivenOf key = s.asksGivenOf key := by
  unfold FlowDriverState.got
  split <;> exact ⟨rfl, rfl⟩

/-- Giving an item of `key` gives no row and no question of another key. -/
theorem giveItem_counts (s : FlowDriverState) {key other : Key} (differ : other ≠ key) (what : KeptItem) :
    (s.giveItem key what).rowsGiven other = s.rowsGiven other
      ∧ (s.giveItem key what).asksGivenOf other = s.asksGivenOf other := by
  cases what
  · exact ⟨by rw [FlowDriverState.giveItem, rowsGiven_giveRow, ite_eq_right differ], rfl⟩
  · exact ⟨rfl, by rw [FlowDriverState.giveItem, asksGivenOf_giveAsk, ite_eq_right differ]⟩

/-- Once the flow code was given a result of `key`, `give` leaves it given and gives no more rows and
no more questions of `key`. -/
theorem Reachable.give_done_rows_stay {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s)
    {key : Key} (done : s.isDone key = true) :
    s.give.1.isDone key = true ∧ s.give.1.rowsGiven key = s.rowsGiven key
      ∧ s.give.1.asksGivenOf key = s.asksGivenOf key := by
  have kept := h.kept_not_done
  rcases give_cases s with ⟨first, what, rest, keptEq, eq⟩ | ⟨_, _, eq⟩ | ⟨result, what, _, _, owes, eq⟩
      | ⟨result, _, _, _, eq⟩ <;> rw [eq]
  · have other : key ≠ first := fun same => by
      rw [same, kept (first, what) (by rw [keptEq]; exact List.mem_cons_self)] at done
      cases done
    have counts := giveItem_counts ({ s with kept := rest } : FlowDriverState) other what
    exact ⟨by cases what <;> exact done, counts.1, counts.2⟩
  · exact ⟨done, rfl, rfl⟩
  · have other : key ≠ result.key := fun same => by
      rw [same, owed_undone owes] at done
      cases done
    have counts := giveItem_counts s other what
    exact ⟨by cases what <;> exact done, counts.1, counts.2⟩
  · show (s.takeNext.got result).isDone key = true ∧ _ ∧ _
    refine ⟨got_isDone _ result (by rw [(takeNext_tame s).isDone]; exact done), ?_, ?_⟩
    · rw [(got_counts _ result key).1, (takeNext_tame s).rowsGiven]
    · rw [(got_counts _ result key).2, (takeNext_tame s).asksGivenOf]

/-- When `give` first gives the flow code a result of `key`, every row and every question that result
counts was given before it. -/
theorem give_result_after_rows (s : FlowDriverState) {key : Key} (before : s.isDone key = false)
    (after : s.give.1.isDone key = true) :
    ∀ result ∈ s.give.1.done, result.key = key →
      result.emitted ≤ s.give.1.rowsGiven key ∧ result.asks.length ≤ s.give.1.asksGivenOf key := by
  rcases give_cases s with ⟨first, what, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨given, what, _, _, _, eq⟩
      | ⟨given, _, _, owes, eq⟩ <;> rw [eq] at after ⊢
  · have same : s.isDone key = true := by cases what <;> exact after
    rw [before] at same
    cases same
  · have same : s.isDone key = true := after
    rw [before] at same
    cases same
  · have same : s.isDone key = true := by cases what <;> exact after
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
        show result.emitted ≤ s.takeNext.rowsGiven key ∧ result.asks.length ≤ s.takeNext.asksGivenOf key
        rw [(takeNext_tame s).rowsGiven, (takeNext_tame s).asksGivenOf, ← its]
        exact (owed_none owes).resolve_left (by rw [undone]; simp)

/-- When `give` first gives the flow code a result of `key`, every question that result counts was
given before it. -/
theorem asked_before_result (s : FlowDriverState) {key : Key} (before : s.isDone key = false)
    (after : s.give.1.isDone key = true) :
    ∀ result ∈ s.give.1.done, result.key = key → result.asks.length ≤ s.give.1.asksGivenOf key :=
  fun result mem its => (give_result_after_rows s before after result mem its).2

/-- While no row or question waits to be given and the next result owes an item, `give` gives that
item of its key and keeps the result next: a task's rows and questions come one at a time right
before its result. -/
theorem give_row_keeps_next (s : FlowDriverState) {result : FlowResult} {what : KeptItem} (kept : s.kept = [])
    (next : s.next = some result) (owes : s.owed result = some what) :
    s.give = (s.giveItem result.key what, some result.key) ∧ (s.giveItem result.key what).next = some result
      ∧ (s.giveItem result.key what).kept = [] := by
  refine ⟨?_, by cases what <;> exact next, by cases what <;> exact kept⟩
  unfold FlowDriverState.give
  rw [kept, next]
  simp only [owes]

/-- A reader is read only in the flow call that created it: in another, the read is refused
(`RuntimeError`), and only such a read is; a refused read changes nothing. -/
theorem nextItem_refused (s : FlowDriverState) (call : FlowCallPath) (id : Nat) :
    ((s.nextItem call id).2 = .refused ↔ ∃ reader, s.readers.find? (·.id == id) = some reader ∧ reader.call ≠ call)
      ∧ ((s.nextItem call id).2 = .refused → (s.nextItem call id).1 = s) := by
  have never : ∀ (r : Reader) items over, (r.next items over).2 ≠ .refused := by
    intro r items over
    unfold Reader.next
    split
    · nofun
    · split
      · nofun
      · split <;> nofun
  unfold FlowDriverState.nextItem
  split
  · rename_i none
    refine ⟨⟨nofun, fun ⟨_, found, _⟩ => ?_⟩, nofun⟩
    rw [none] at found
    cases found
  · rename_i reader found
    by_cases same : reader.call = call
    · rw [ite_eq_right (by simp [same])]
      refine ⟨⟨fun refused => absurd refused (never _ _ _), fun ⟨r, held, differs⟩ => ?_⟩,
        fun refused => absurd refused (never _ _ _)⟩
      rw [found] at held
      cases held
      exact absurd same differs
    · rw [ite_eq_left (by simp [same])]
      exact ⟨⟨fun _ => ⟨reader, found, same⟩, fun _ => rfl⟩, fun _ => rfl⟩

/-! ## Each reader has an id of its own -/

/-- The ids of the readers are 0, 1, … up to the id of the next, in the order flow code created
them. -/
theorem Reachable.ids_numbered {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    s.readers.map (·.id) = List.range s.readerIds := by
  have framed : ∀ {s t : FlowDriverState}, Frame s t → s.readers.map (·.id) = List.range s.readerIds →
      t.readers.map (·.id) = List.range t.readerIds := fun frame ih => by
    rw [frame.ids, frame.readerIds]; exact ih
  induction h with
  | start => rfl
  | createTop _ ih => exact framed (create_frame _ none) ih
  | create up _ _ ih => exact framed (create_frame _ _) ih
  | add call key cancelUnawaited _ ih => exact framed (add_frame _ call key cancelUnawaited) ih
  | wait call key _ ih => exact framed (wait_frame _ call key) ih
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
    show (unwaitReaders s.readers fun _ => true).map (·.id) = List.range s.readerIds
    simpa [unwaitReaders, List.map_map, Function.comp_def, apply_ite] using ih
  | closeRest _ ih => exact framed (closeEach_frame _ _) ih
  | @emitted s key _ ih =>
    have frame := (emitted_frame s key).2
    show (s.emitted key).readers.map (·.id) = List.range (s.emitted key).readerIds
    exact frame.ids.trans (ih.trans (congrArg List.range frame.readerIds.symm))
  | @read s call key _ ih =>
    obtain ⟨_, ids, count⟩ := read_frame s call key
    rw [ids, count, List.range_succ, ih]
  | nextItem call id _ ih => exact framed (nextItem_frame _ call id) ih
  | arrivals call oracle marks sources _ ih => exact framed (arrivals_frame _ call oracle marks sources) ih
  | addSource id source _ ih => exact framed (addSource_frame _ id source) ih
  | nextArrival env call id _ ih => exact framed (nextArrival_frame _ env call id) ih
  | closeArrivals id _ ih => exact framed (closeArrivals_frame _ id) ih
  | started key _ ih => exact framed (started_frame _ key) ih
  | @asked s key _ ih =>
    have frame := (keep_frame s key .question).2
    have only : (s.asked key).1 = _ := asked_only s key
    rw [only]
    exact frame.ids.trans (ih.trans (congrArg List.range frame.readerIds.symm))
  | answer key number _ ih => exact framed (AsksOnly.frame (answer_only _ key number)) ih
  | notify call key _ ih => exact framed (CountsOnly.frame (notify_only _ call key)) ih
  | awaitOutcome call handle key known _ ih => exact framed (OutcomesOnly.frame (awaitOutcome_only _ call handle key known)) ih
  | decided handles known _ ih => exact framed (DecidedOnly.frame (decided_only _ handles known)) ih
  | deadline call time fresh _ ih => exact framed (CountsOnly.frame (deadline_only _ call time fresh)) ih
  | tick now _ ih => exact framed (DecidedOnly.frame (due_only _ _ _)) ih
  | dueRecorded _ ih => exact framed (DecidedOnly.frame (due_only _ _ _)) ih

/-- Each reader has an id below the id of the next, and no two have the same id. -/
theorem Reachable.ids_distinct {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    (∀ reader ∈ s.readers, reader.id < s.readerIds) ∧ s.readers.Pairwise fun a b => a.id ≠ b.id := by
  have numbered := h.ids_numbered
  refine ⟨fun reader mem => ?_, ?_⟩
  · have listed : reader.id ∈ s.readers.map (·.id) := List.mem_map_of_mem mem
    rw [numbered, List.mem_range] at listed
    exact listed
  · have distinct : (s.readers.map (·.id)).Nodup := by
      rw [numbered]
      exact List.nodup_range
    exact List.pairwise_map.mp distinct

/-! ## The questions answered -/

/-- Every question noted answered was found by the poll or given to the flow code. -/
def AnswersAgree (s : FlowDriverState) : Prop :=
  ∀ q ∈ s.answered, q.2 < s.asksTakenOf q.1 ∨ q.2 < s.asksGivenOf q.1

theorem AnswersAgree.grow {s t : FlowDriverState} (h : AnswersAgree s) (answered : t.answered = s.answered)
    (taken : t.asksTaken = s.asksTaken) (given : ∀ key, s.asksGivenOf key ≤ t.asksGivenOf key) : AnswersAgree t := by
  intro q mem
  rw [answered] at mem
  have taken : t.asksTakenOf q.1 = s.asksTakenOf q.1 := by simp [FlowDriverState.asksTakenOf, taken]
  rw [taken]
  exact (h q mem).imp id fun below => Nat.lt_of_lt_of_le below (given q.1)

theorem AnswersAgree.tame {s t : FlowDriverState} (h : AnswersAgree s) (tame : Tame s t) : AnswersAgree t :=
  h.grow tame.answered tame.asksTaken fun key => Nat.le_of_eq (tame.asksGivenOf key).symm

theorem giveItem_asks (s : FlowDriverState) (key : Key) (what : KeptItem) :
    (s.giveItem key what).answered = s.answered ∧ (s.giveItem key what).asksTaken = s.asksTaken
      ∧ ∀ other, s.asksGivenOf other ≤ (s.giveItem key what).asksGivenOf other := by
  cases what
  · exact ⟨rfl, rfl, fun _ => Nat.le_refl _⟩
  · refine ⟨rfl, rfl, fun other => ?_⟩
    show s.asksGivenOf other ≤ (s.giveAsk key).asksGivenOf other
    rw [asksGivenOf_giveAsk]
    split
    · rename_i same; subst same; omega
    · omega

theorem got_asks (s : FlowDriverState) (result : FlowResult) :
    (s.got result).answered = s.answered ∧ (s.got result).asksTaken = s.asksTaken
      ∧ (s.got result).asksGiven = s.asksGiven := by
  unfold FlowDriverState.got
  split <;> exact ⟨rfl, rfl, rfl⟩

/-- A give leaves the questions found and answered as they were, and gives no fewer questions. -/
theorem give_asks (s : FlowDriverState) :
    s.give.1.answered = s.answered ∧ s.give.1.asksTaken = s.asksTaken
      ∧ ∀ key, s.asksGivenOf key ≤ s.give.1.asksGivenOf key := by
  rcases give_cases s with ⟨key, what, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨result, what, _, _, _, eq⟩
      | ⟨result, _, _, _, eq⟩ <;> rw [eq]
  · exact giveItem_asks _ key what
  · exact ⟨rfl, rfl, fun _ => Nat.le_refl _⟩
  · exact giveItem_asks _ _ what
  · obtain ⟨answered, taken, given⟩ := got_asks s.takeNext result
    refine ⟨answered.trans (takeNext_tame s).answered, taken.trans (takeNext_tame s).asksTaken, fun key => ?_⟩
    show s.asksGivenOf key ≤ (s.takeNext.got result).asksGivenOf key
    rw [show (s.takeNext.got result).asksGivenOf key = s.takeNext.asksGivenOf key by
      simp [FlowDriverState.asksGivenOf, given], (takeNext_tame s).asksGivenOf]
    exact Nat.le_refl _

theorem AnswersAgree.asked {s : FlowDriverState} (h : AnswersAgree s) (key : Key) : AnswersAgree (s.asked key).1 := by
  unfold FlowDriverState.asked
  by_cases done : s.isDone key = true
  · rw [ite_eq_left done]; exact h
  · rw [ite_eq_right done]
    have taken : ∀ other, (((key, s.asksTakenOf key + 1) :: s.asksTaken.filter (·.1 != key)).lookup other).getD 0
        = if other = key then s.asksTakenOf key + 1 else s.asksTakenOf other := fun other => lookup_bump _ _ _ _
    have kept : ∀ other, (s.keep key .question).asksGivenOf other = s.asksGivenOf other := by
      intro other; unfold FlowDriverState.keep; split <;> rfl
    intro q mem
    show q.2 < (((key, s.asksTakenOf key + 1) :: s.asksTaken.filter (·.1 != key)).lookup q.1).getD 0
      ∨ q.2 < (s.keep key .question).asksGivenOf q.1
    rw [taken, kept]
    have old : q ∈ s.answered → q.2 < (if q.1 = key then s.asksTakenOf key + 1 else s.asksTakenOf q.1)
        ∨ q.2 < s.asksGivenOf q.1 := fun held => by
      rcases h q held with below | below
      · left; split
        · rename_i its; rw [its] at below; omega
        · exact below
      · exact Or.inr below
    have mem : q ∈ (if s.readsAsks key then s.answered else s.answered ++ [(key, s.asksTakenOf key)]) := mem
    split at mem
    · exact old mem
    · rcases List.mem_append.mp mem with held | new
      · exact old held
      · simp only [List.mem_singleton] at new
        subst new
        left; simp

theorem AnswersAgree.answer {s : FlowDriverState} (h : AnswersAgree s) (key : Key) (number : Nat) :
    AnswersAgree (s.answer key number).1 := by
  intro q mem
  have mem : q ∈ (if decide (number < s.asksGivenOf key) && !s.answered.contains (key, number) then
      s.answered ++ [(key, number)] else s.answered) := mem
  split at mem
  · rename_i taken
    rcases List.mem_append.mp mem with held | new
    · exact h q held
    · simp only [List.mem_singleton] at new
      subst new
      simp only [Bool.and_eq_true, decide_eq_true_eq] at taken
      exact Or.inr taken.1
  · exact h q mem

theorem Reachable.answersAgree {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    AnswersAgree s := by
  induction h with
  | start => intro _ mem; cases mem
  | createTop _ ih => exact ih.tame (create_tame _ none)
  | create up _ _ ih => exact ih.tame (create_tame _ _)
  | add call key cancelUnawaited _ ih => exact ih.tame (add_tame _ call key cancelUnawaited)
  | wait call key _ ih => exact ih.tame (wait_tame _ call key)
  | followUp result _ ih => exact ih.tame (followUp_tame replay _ result)
  | @give s _ ih => exact ih.grow (give_asks s).1 (give_asks s).2.1 (give_asks s).2.2
  | cancelled call _ ih => exact ih.tame (cancelled_tame _ call)
  | ended call how _ ih => exact ih.tame (ended_tame _ call how)
  | attach _ ih => exact ih.tame (attach_tame _)
  | closeStuck ready _ ih => exact ih.tame (closeStuck_tame _ ready)
  | endStuck ready _ ih => exact ih.tame (endStuck_tame _ ready)
  | cancelRest _ ih => exact ih.tame (cancelRest_tame _)
  | closeRest _ ih => exact ih.tame (closeRest_tame _)
  | @emitted s key _ ih =>
    exact ih.grow (by unfold FlowDriverState.emitted FlowDriverState.keep; split <;> rfl)
      (by unfold FlowDriverState.emitted FlowDriverState.keep; split <;> rfl)
      (fun _ => by unfold FlowDriverState.emitted FlowDriverState.keep; split <;> exact Nat.le_refl _)
  | @read s call key _ ih =>
    have owned := ownWaited_tame s (some call) key
    have queued := (enqueue_tame { s.ownWaited (some call) key with
      readers := (s.ownWaited (some call) key).readers
        ++ [{ id := (s.ownWaited (some call) key).readerIds, key := key, call := call }],
      readerIds := (s.ownWaited (some call) key).readerIds + 1 } key).1
    exact ih.grow (queued.answered.trans owned.answered) (queued.asksTaken.trans owned.asksTaken)
      fun k => by rw [show (s.read call key).1.asksGivenOf k = _ from queued.asksGivenOf k]; exact Nat.le_of_eq (owned.asksGivenOf k).symm
  | @nextItem s call id _ ih =>
    rcases nextItem_cases s call id with eq | eq <;> rw [eq]
    · exact ih
    · exact ih.grow rfl rfl fun _ => Nat.le_refl _
  | arrivals call oracle marks sources _ ih => exact ih.tame (arrivals_tame _ call oracle marks sources)
  | addSource id source _ ih => exact ih.tame (addSource_tame _ id source)
  | nextArrival env call id _ ih => exact ih.tame (nextArrival_advanced _ env call id).tame
  | closeArrivals id _ ih => exact ih.tame (closeArrivals_tame _ id)
  | started key _ ih => exact ih.tame (started_tame _ key)
  | asked key _ ih => exact ih.asked key
  | answer key number _ ih => exact ih.answer key number
  | notify call key _ ih => exact ih.tame (CountsOnly.tame (notify_only _ call key))
  | awaitOutcome call handle key known _ ih => exact ih.tame (OutcomesOnly.tame (awaitOutcome_only _ call handle key known))
  | decided handles known _ ih => exact ih.tame (decided_tame _ handles known)
  | deadline call time fresh _ ih => exact ih.tame (CountsOnly.tame (deadline_only _ call time fresh))
  | tick now _ ih => exact ih.tame (due_tame _ _ _)
  | dueRecorded _ ih => exact ih.tame (due_tame _ _ _)

/-- Every question that got an answer was found by the poll, or given to the flow code: the driver
answers at once a question the poll found while nothing read its task's questions (`asked`), and flow
code answers a question it was given (`answer`). -/
theorem Reachable.answered_given {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    ∀ q ∈ s.answered, q.2 < s.asksTakenOf q.1 ∨ q.2 < s.asksGivenOf q.1 :=
  h.answersAgree

/-- An answer to a question that got one, or that the flow code was not given, is refused and
changes nothing. -/
theorem answer_refused (s : FlowDriverState) (key : Key) (number : Nat)
    (refused : (key, number) ∈ s.answered ∨ s.asksGivenOf key ≤ number) : s.answer key number = (s, false) := by
  have no : (decide (number < s.asksGivenOf key) && !s.answered.contains (key, number)) = false := by
    rcases refused with held | far
    · simp [held]
    · simp; omega
  simp only [FlowDriverState.answer, no, Bool.false_eq_true, ↓reduceIte]

/-- An answer to a question given that got none is taken, once. -/
theorem answer_taken (s : FlowDriverState) (key : Key) (number : Nat) (given : number < s.asksGivenOf key)
    (fresh : (key, number) ∉ s.answered) :
    s.answer key number = ({ s with answered := s.answered ++ [(key, number)] }, true) := by
  have yes : (decide (number < s.asksGivenOf key) && !s.answered.contains (key, number)) = true := by
    simp [given, fresh]
  simp only [FlowDriverState.answer, yes, ↓reduceIte]

/-- A question the poll finds while no flow call reads the questions of its task is answered at
once. -/
theorem asked_unread (s : FlowDriverState) (key : Key) (undone : s.isDone key = false) (unread : s.readsAsks key = false) :
    (s.asked key).2 = true ∧ (key, s.asksTakenOf key) ∈ (s.asked key).1.answered := by
  simp [FlowDriverState.asked, undone, unread]

/-! ## No flow call waits for an answer nothing will give -/

/-- `closeStuck` closes no flow call while a task the driver queued is still to give its result. -/
theorem closeStuck_waits_for_open (s : FlowDriverState) (ready : Bool) (waiting : s.«open» ≠ []) :
    s.closeStuck ready = (s, false) := by
  have : s.answerable ready = true := by
    unfold answerable
    cases hs : s.«open» with
    | nil => exact absurd hs waiting
    | cons _ _ => simp
  simp [FlowDriverState.closeStuck, this]

/-! ## The questions noted answered only grow -/

/-- A call that is not about the questions leaves the questions noted answered as they were. -/
theorem give_answered (s : FlowDriverState) : s.give.1.answered = s.answered :=
  (give_asks s).1

theorem ended_answered (s : FlowDriverState) (call : FlowCallPath) (how : TaskEnd) :
    (s.ended call how).1.answered = s.answered :=
  (ended_tame s call how).answered

theorem closeEach_answered (paths : List FlowCallPath) (s : FlowDriverState) :
    (paths.foldl (fun s path => s.endCall path .closed) s).answered = s.answered :=
  (closeEach_tame s paths).answered

theorem endStuck_answered (s : FlowDriverState) (ready : Bool) : (s.endStuck ready).answered = s.answered :=
  (endStuck_tame s ready).answered

theorem closeStuck_answered (s : FlowDriverState) (ready : Bool) : (s.closeStuck ready).1.answered = s.answered :=
  (closeStuck_tame s ready).answered

theorem followUp_answered (replay : List (Key × Nat)) (s : FlowDriverState) (result : FlowResult) :
    (followUp replay s result).answered = s.answered :=
  (followUp_tame replay s result).answered

/-- The poll of a question keeps every question noted answered, and notes the question it keeps
when nothing reads it. -/
theorem asked_answered (s : FlowDriverState) (key : Key) :
    (∀ q ∈ s.answered, q ∈ (s.asked key).1.answered)
      ∧ ((s.asked key).2 = true → (key, s.asksTakenOf key) ∈ (s.asked key).1.answered) := by
  unfold FlowDriverState.asked
  by_cases done : s.isDone key = true
  · rw [ite_eq_left done]
    exact ⟨fun _ mem => mem, nofun⟩
  · rw [ite_eq_right done]
    constructor
    · intro q mem
      show q ∈ (if s.readsAsks key then s.answered else s.answered ++ [(key, s.asksTakenOf key)])
      split
      · exact mem
      · exact List.mem_append_left _ mem
    · intro unread
      have unread : s.readsAsks key = false := by simpa using unread
      show (key, s.asksTakenOf key) ∈ (if s.readsAsks key then s.answered else s.answered ++ [(key, s.asksTakenOf key)])
      rw [unread]
      exact List.mem_append_right _ List.mem_cons_self

/-- An answer of flow code keeps every question noted answered, and notes the question when it is
taken. -/
theorem answer_answered (s : FlowDriverState) (key : Key) (number : Nat) :
    (∀ q ∈ s.answered, q ∈ (s.answer key number).1.answered)
      ∧ ((s.answer key number).2 = true → (key, number) ∈ (s.answer key number).1.answered) := by
  constructor
  · intro q mem
    show q ∈ (if decide (number < s.asksGivenOf key) && !s.answered.contains (key, number) then
      s.answered ++ [(key, number)] else s.answered)
    split
    · exact List.mem_append_left _ mem
    · exact mem
  · intro taken
    show (key, number) ∈ (if decide (number < s.asksGivenOf key) && !s.answered.contains (key, number) then
      s.answered ++ [(key, number)] else s.answered)
    simp only [show (decide (number < s.asksGivenOf key) && !s.answered.contains (key, number)) = true from taken,
      ↓reduceIte]
    exact List.mem_append_right _ List.mem_cons_self

/-- A question flow code's answer is taken for was not noted answered. -/
theorem answer_unnoted (s : FlowDriverState) (key : Key) (number : Nat) (taken : (s.answer key number).2 = true) :
    (key, number) ∉ s.answered := by
  intro mem
  have noted : s.answered.contains (key, number) = true := List.elem_iff.mpr mem
  have both : (decide (number < s.asksGivenOf key) && !s.answered.contains (key, number)) = true := taken
  rw [noted] at both
  simp at both

end FlowDriverState

/-- info: 'Contraagent.FlowDriverState.Reachable.numbers_in_order' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.numbers_in_order

/-- info: 'Contraagent.FlowDriverState.Reachable.ended_saw_all' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.ended_saw_all

/-- info: 'Contraagent.FlowDriverState.Reachable.stuck_reads_nothing' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.stuck_reads_nothing

/-- info: 'Contraagent.FlowDriverState.Reachable.give_done_rows_stay' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.give_done_rows_stay

/-- info: 'Contraagent.FlowDriverState.give_result_after_rows' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.give_result_after_rows

/-- info: 'Contraagent.FlowDriverState.Reachable.ids_distinct' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.ids_distinct

/-- info: 'Contraagent.FlowDriverState.Reachable.answered_given' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.answered_given

/-- info: 'Contraagent.FlowDriverState.Reachable.reader_in_order' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.reader_in_order

end Contraagent
