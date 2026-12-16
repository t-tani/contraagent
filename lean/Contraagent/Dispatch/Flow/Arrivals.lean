import Contraagent.Dispatch.Flow.Emitted
import Contraagent.Dispatch.Flow.Calls
import Contraagent.Runs.Arrivals.Record

/-!
# An `Arrivals` follows its record, then the order in which its items arrive

Flow code reads the items of several sources through an `Arrivals`: the rows of tasks, each
through an `EmittedRows` that the `Arrivals` reads in its place, the results of tasks, their
questions, the outcomes of notices flow code sent tasks, and deadlines. The driver gives the flow code
each item, a row in `giveRow`, a result in `got`, a question in `raiseAsks`, an outcome in `decided`
and a deadline in `due`, and keeps them in that order (`gave`). An `Arrivals` follows the record it was given while the record's item
at its place is available from the record, and gives the first item given that it did not give
once it no longer follows it.

`Reachable.follows`: while an `Arrivals` follows its record, what it gave is the record's first
items. So one that followed its record to its end gave the record, whatever order the driver gave
the items in (`Reachable.oracle_determines`, and `oracle_determines` of two records the driver
reaches with any results, rows and orders): what it gave is a function of the record alone. Any
order in which its items could arrive is one an `Arrivals` may give; the record is one of them,
and it gives each of its items once that item was given to the flow code.

`Reachable.taken_given`, `Reachable.taken_once`, `Reachable.rows_in_order`: every item an
`Arrivals` gave was given to the flow code, and is of one of its sources, a result or an outcome it
has as a source (`ArrivalItem.source`) or a row of the task of an `EmittedRows` it reads; it gave
none twice. `Reachable.taken_given` is restated so: before outcomes, an item that is no row was a
result. An `EmittedRows`
that an `Arrivals` reads is read by that `Arrivals` alone, is one its flow call created, no read
waits on it, and the rows of its task that the `Arrivals` gave are the last rows the
`EmittedRows` got, in the order they were emitted (`Reachable.numbers_in_order` still holds of
it). A source may join an `Arrivals` only so (`fits`): flow code that asks the `EmittedRows` for a
row is refused (`nextRow_refused`).

`Reachable.nextArrival_item`: an item an `Arrivals` gives is, while it follows its record, the
record's item at its place, available from the record, and it then still follows the record and
the driver records nothing; else it is the first item the driver gave that is the next of one of
its sources, which it did not give, and the driver records it with its place
(`arrivalRows`).

`Reachable.waits_undecided`: a read that waits while the `Arrivals` still follows its record waits
for the record's item at its place: the item is the next of one of its sources; of a result or a
row, its task did not start in the current invocation and gave no result, so the task is open,
given to the queue with no result given; of an outcome, the outcome was not given.
`Reachable.arrivals_wait_open`: every `Arrivals` that waits has a source whose task is open, or an
outcome source whose outcome was not given (`WaitsOn`), for a give of an item wakes each `Arrivals`
that waits with a source of its task, and a give of an outcome each that waits with it as a source.
So when the driver closes the flow calls that nothing will answer, and the task of each outcome not
given that an `Arrivals` has as a source is open, no `Arrivals` waits, and the closed flow calls'
`Arrivals` no longer wait (`Reachable.stuck_arrivals`), as the other waits. The driver does not know
that a notice's task answers its outcome; the run does, and gives that hypothesis
(`Pipeline/Pipeline/Arrivals.lean`'s `Reachable.closeStuck_arrivals`). These three theorems are
restated so, for an outcome source: before outcomes, every `Arrivals` that waited had a source whose
task was open.

`Reachable.closeArrivals_cancels`: closing an `Arrivals` cancels the task of each source on which it
still waited, an open `EmittedRows` or a result it did not give, that has a creator and that
nothing waits for any more, and nothing else; each once, and each a task given to the queue. An
outcome source cancels nothing: it is no wait for its task.
`endCall_cancels`: the end of a flow call cancels nothing by closing its `EmittedRows` and its
`Arrivals`: what it cancels is of the tasks the flow call created or waited for, once it ends
`closed`.

The record each `Arrivals` keeps of its rows holds in every record the driver reaches
(`ArrivalsAgree.record`): what a reader reads of the record it was given and the rows the driver
recorded is what it gave, once the driver recorded a row of it, and the record before. A flow call
and a number name one `Arrivals` (`ArrivalsAgree.distinct`, `FlowCallPath.id_inj`).
`Pipeline/Pipeline/Arrivals.lean` joins this with the arrivals log.

The calls that give no item keep what the `Arrivals` depend on (`Quiet`, `Keeps`, and one such
theorem for each call), and each call of an `Arrivals` keeps them agreeing (`ArrivalsHold`).
-/

namespace Contraagent

/-- What a call that gives no item keeps of an `Arrivals`: all but whether it is open and whether
its flow code waits. -/
def Arrivals.core (a : Arrivals) :
    Nat × FlowCallPath × Nat × List ArrivalSource × List ArrivalItem × List ArrivalItem × Bool × List (Option ArrivalMark) :=
  (a.id, a.call, a.number, a.sources, a.taken, a.oracle, a.follows, a.marks)

namespace FlowDriverState

/-! ## What the `Arrivals` depend on -/

/-- The numbers of the rows of `key` among `items`, in their order. -/
def rowNumbers (key : Key) (items : List ArrivalItem) : List Nat :=
  items.filterMap fun item => if item.key == key then item.row else none

/-- Whether the driver recorded a row of the `Arrivals` `a`: an item it gave while it did not
follow its record. -/
def wrote (s : FlowDriverState) (a : Arrivals) : Bool :=
  s.arrivalRows.any fun row => row.call == a.call.id && row.arrivals == a.number

/-- `r` is the `EmittedRows` `old` of `s`: of its id, its key and its flow call; and when an
`Arrivals` of `s` reads `old` and no read waits on it, as it was, or closed. -/
def KeptRows (s : FlowDriverState) (old r : EmittedRows) : Prop :=
  old.id = r.id ∧ old.key = r.key ∧ old.call = r.call
    ∧ (s.inArrivals old.id = true → old.waiting = false → r = old ∨ r = old.shut)

/-- `t` keeps of `s` what the `Arrivals` depend on: every `Arrivals` but whether it is open and
whether it waits, the rows recorded of them, how many each flow call created, each `EmittedRows`
(`KeptRows`), but for new ones, of ids `s` did not have; the items given, with more after them;
the keys queued, and the results given. -/
structure Keeps (s t : FlowDriverState) : Prop where
  cores : t.arrivalsMade.map (·.core) = s.arrivalsMade.map (·.core)
  arrivalsIds : t.arrivalsIds = s.arrivalsIds
  records : t.arrivalRows = s.arrivalRows
  numbers : ∀ path, t.nextNumber path = s.nextNumber path
  rowsFrom : ∀ r ∈ t.emittedRows, (∃ old ∈ s.emittedRows, KeptRows s old r) ∨ s.emittedIds ≤ r.id
  rowsKept : ∀ old ∈ s.emittedRows, ∃ r ∈ t.emittedRows, r.id = old.id ∧ r.key = old.key
  emittedIds : s.emittedIds ≤ t.emittedIds
  gave : s.gave <+: t.gave
  queued : ∀ key ∈ s.queuedKeys, key ∈ t.queuedKeys
  done : ∀ key, s.isDone key = true → t.isDone key = true

/-- `t` keeps what `Keeps` says of `s`, and gives nothing: the same items given, the same rows
given, the same results given, no key less open, and no `Arrivals` that waits but those that
waited, as they were. -/
structure Quiet (s t : FlowDriverState) : Prop extends Keeps s t where
  sameGave : t.gave = s.gave
  given : t.emittedGiven = s.emittedGiven
  sameDone : t.done = s.done
  opened : ∀ key ∈ s.«open», key ∈ t.«open»
  calm : ∀ b ∈ t.arrivalsMade, b.waiting = true → b ∈ s.arrivalsMade
  dueGiven : t.dueGiven = s.dueGiven

theorem shut_shut (r : EmittedRows) : r.shut.shut = r.shut := rfl

theorem unwaited_of (r : EmittedRows) (calm : r.waiting = false) : r.unwaited = r := by
  cases r; simp_all

theorem inArrivals_cores {s t : FlowDriverState} (cores : t.arrivalsMade.map (·.core) = s.arrivalsMade.map (·.core))
    (id : Nat) : t.inArrivals id = s.inArrivals id := by
  have each : ∀ (made : List Arrivals), made.any (fun a => a.sources.contains (.rows id))
      = (made.map (·.core)).any fun c => c.2.2.2.1.contains (.rows id) := by
    intro made; rw [List.any_map]; rfl
  unfold FlowDriverState.inArrivals
  rw [each, each, cores]

theorem Keeps.refl (s : FlowDriverState) : Keeps s s :=
  ⟨rfl, rfl, rfl, fun _ => rfl, fun r mem => Or.inl ⟨r, mem, rfl, rfl, rfl, fun _ _ => Or.inl rfl⟩,
    fun r mem => ⟨r, mem, rfl, rfl⟩, Nat.le_refl _, List.prefix_refl _, fun _ mem => mem, fun _ done => done⟩

theorem Keeps.trans {s t u : FlowDriverState} (first : Keeps s t) (second : Keeps t u) : Keeps s u := by
  refine ⟨second.cores.trans first.cores, second.arrivalsIds.trans first.arrivalsIds,
    second.records.trans first.records, fun path => (second.numbers path).trans (first.numbers path), ?_, ?_,
    Nat.le_trans first.emittedIds second.emittedIds, first.gave.trans second.gave,
    fun key mem => second.queued key (first.queued key mem), fun key done => second.done key (first.done key done)⟩
  · intro r mem
    rcases second.rowsFrom r mem with ⟨mid, held, kept⟩ | fresh
    · rcases first.rowsFrom mid held with ⟨old, oldHeld, was⟩ | fresh
      · refine Or.inl ⟨old, oldHeld, was.1.trans kept.1, was.2.1.trans kept.2.1, was.2.2.1.trans kept.2.2.1,
          fun read calm => ?_⟩
        have read' : t.inArrivals mid.id = true := by rw [inArrivals_cores first.cores, ← was.1]; exact read
        rcases was.2.2.2 read calm with same | shut
        · rw [same] at kept read'
          exact kept.2.2.2 read' calm
        · rw [shut] at kept read'
          rcases kept.2.2.2 read' rfl with same | twice
          · exact Or.inr same
          · exact Or.inr twice
      · exact Or.inr (kept.1 ▸ Nat.le_trans (Nat.le_refl _) fresh)
    · exact Or.inr (Nat.le_trans first.emittedIds fresh)
  · intro old mem
    obtain ⟨mid, held, id, key⟩ := first.rowsKept old mem
    obtain ⟨r, rHeld, rId, rKey⟩ := second.rowsKept mid held
    exact ⟨r, rHeld, rId.trans id, rKey.trans key⟩

theorem Quiet.refl (s : FlowDriverState) : Quiet s s :=
  ⟨Keeps.refl s, rfl, rfl, rfl, fun _ mem => mem, fun _ mem _ => mem, rfl⟩

/-- A call about the questions changes nothing an `Arrivals` reads. -/
theorem AsksOnly.quiet {s t : FlowDriverState} (only : AsksOnly s t) : Quiet s t := by
  rw [only]; exact { Quiet.refl s with }

theorem OutcomesOnly.quiet {s t : FlowDriverState} (only : OutcomesOnly s t) : Quiet s t := by
  rw [only]; exact { Quiet.refl s with }

theorem Quiet.trans {s t u : FlowDriverState} (first : Quiet s t) (second : Quiet t u) : Quiet s u :=
  ⟨first.toKeeps.trans second.toKeeps, second.sameGave.trans first.sameGave, second.given.trans first.given,
    second.sameDone.trans first.sameDone, fun key mem => second.opened key (first.opened key mem),
    fun b mem waits => first.calm b (second.calm b mem waits) waits, second.dueGiven.trans first.dueGiven⟩

/-- A call that changes each `Arrivals` only in whether it is open and whether it waits, so that
one that waits after it is one that waited before it, each `EmittedRows` as `KeptRows` allows, and
of what the `Arrivals` depend on and what is given nothing else, is quiet. -/
theorem Quiet.of {s t : FlowDriverState}
    (made : ∃ g : Arrivals → Arrivals, (∀ a, (g a).core = a.core ∧ ((g a).waiting = true → g a = a))
      ∧ t.arrivalsMade = s.arrivalsMade.map g)
    (rows : ∃ g : EmittedRows → EmittedRows, (∀ r, KeptRows s r (g r)) ∧ t.emittedRows = s.emittedRows.map g)
    (arrivalsIds : t.arrivalsIds = s.arrivalsIds) (records : t.arrivalRows = s.arrivalRows)
    (numbers : ∀ path, t.nextNumber path = s.nextNumber path) (emittedIds : t.emittedIds = s.emittedIds)
    (gave : t.gave = s.gave) (given : t.emittedGiven = s.emittedGiven) (done : t.done = s.done)
    (queued : ∀ key ∈ s.queuedKeys, key ∈ t.queuedKeys) (opened : ∀ key ∈ s.«open», key ∈ t.«open»)
    (due : t.dueGiven = s.dueGiven := by rfl) : Quiet s t := by
  obtain ⟨g, keeps, madeIs⟩ := made
  obtain ⟨f, kept, rowsIs⟩ := rows
  refine ⟨⟨?_, arrivalsIds, records, numbers, ?_, ?_, by rw [emittedIds]; exact Nat.le_refl _, by rw [gave]; exact List.prefix_refl _,
    queued, fun key isDone => by unfold FlowDriverState.isDone at *; rw [done]; exact isDone⟩,
    gave, given, done, opened, ?_, due⟩
  · rw [madeIs, List.map_map]
    exact List.map_congr_left fun a _ => (keeps a).1
  · intro r mem
    rw [rowsIs] at mem
    obtain ⟨old, held, rfl⟩ := List.mem_map.mp mem
    exact Or.inl ⟨old, held, kept old⟩
  · intro old mem
    exact ⟨f old, by rw [rowsIs]; exact List.mem_map_of_mem mem, (kept old).1.symm, (kept old).2.1.symm⟩
  · intro b mem waits
    rw [madeIs] at mem
    obtain ⟨a, held, rfl⟩ := List.mem_map.mp mem
    rw [(keeps a).2 waits]
    exact held

/-- What leaves every `Arrivals` as it was. -/
theorem made_same {s t : FlowDriverState} (same : t.arrivalsMade = s.arrivalsMade) :
    ∃ g : Arrivals → Arrivals, (∀ a, (g a).core = a.core ∧ ((g a).waiting = true → g a = a))
      ∧ t.arrivalsMade = s.arrivalsMade.map g :=
  ⟨fun a => a, fun _ => ⟨rfl, fun _ => rfl⟩, by rw [same, List.map_id']⟩

/-- What leaves every `EmittedRows` as it was. -/
theorem rows_same {s t : FlowDriverState} (same : t.emittedRows = s.emittedRows) :
    ∃ g : EmittedRows → EmittedRows, (∀ r, KeptRows s r (g r)) ∧ t.emittedRows = s.emittedRows.map g :=
  ⟨fun r => r, fun _ => ⟨rfl, rfl, rfl, fun _ _ => Or.inl rfl⟩, by rw [same, List.map_id']⟩

/-- A call that changes only what neither the `Arrivals` nor what is given depend on, but the flow
calls, in what is neither their path nor how many `Arrivals` each created, and the keys queued and
open, of which it loses none, is quiet. -/
theorem Quiet.same {s t : FlowDriverState} (made : t.arrivalsMade = s.arrivalsMade) (rows : t.emittedRows = s.emittedRows)
    (arrivalsIds : t.arrivalsIds = s.arrivalsIds) (records : t.arrivalRows = s.arrivalRows)
    (numbers : ∀ path, t.nextNumber path = s.nextNumber path) (emittedIds : t.emittedIds = s.emittedIds)
    (gave : t.gave = s.gave) (given : t.emittedGiven = s.emittedGiven) (done : t.done = s.done)
    (queued : ∀ key ∈ s.queuedKeys, key ∈ t.queuedKeys) (opened : ∀ key ∈ s.«open», key ∈ t.«open»)
    (due : t.dueGiven = s.dueGiven := by rfl) : Quiet s t :=
  Quiet.of (made_same made) (rows_same rows) arrivalsIds records numbers emittedIds gave given done queued opened due

/-! ## How many `Arrivals` each flow call created -/

theorem nextNumber_map {s t : FlowDriverState} (f : FlowCall → FlowCall)
    (keeps : ∀ c, (f c).path = c.path ∧ (f c).arrivals = c.arrivals) (calls : t.calls = s.calls.map f) (path : FlowCallPath) :
    t.nextNumber path = s.nextNumber path := by
  unfold FlowDriverState.nextNumber FlowDriverState.callOf
  rw [calls, List.find?_map]
  have same : ((fun c : FlowCall => c.path == path) ∘ f) = fun c => c.path == path :=
    funext fun c => by simp only [Function.comp, (keeps c).1]
  rw [same]
  cases s.calls.find? (·.path == path) with
  | none => rfl
  | some c => simp [(keeps c).2]

theorem nextNumber_setCall (s : FlowDriverState) (path : FlowCallPath) (change : FlowCall → FlowCall)
    (keeps : ∀ c, (change c).path = c.path ∧ (change c).arrivals = c.arrivals) (other : FlowCallPath) :
    (s.setCall path change).nextNumber other = s.nextNumber other := by
  refine nextNumber_map (fun c => if c.path == path then change c else c) (fun c => ?_) rfl other
  by_cases here : (c.path == path) = true
  · rw [ite_eq_left here]; exact keeps c
  · rw [ite_eq_right here]; exact ⟨rfl, rfl⟩

theorem nextNumber_append {s t : FlowDriverState} (new : FlowCall) (zero : new.arrivals = 0)
    (calls : t.calls = s.calls ++ [new]) (path : FlowCallPath) : t.nextNumber path = s.nextNumber path := by
  unfold FlowDriverState.nextNumber FlowDriverState.callOf
  rw [calls, List.find?_append]
  cases s.calls.find? (·.path == path) with
  | some c => rfl
  | none =>
    simp only [Option.none_or, List.find?_cons, List.find?_nil]
    split <;> simp [zero]

/-! ## The calls that give nothing are quiet -/

theorem enqueue_quiet (s : FlowDriverState) (key : Key) : Quiet s (s.enqueue key) := by
  rcases enqueue_cases s key with ⟨eq, _⟩ | ⟨_, _, _, eq⟩ | ⟨_, _, _, eq⟩ <;> rw [eq]
  · exact Quiet.refl s
  all_goals
    exact Quiet.same rfl rfl rfl rfl (fun _ => rfl) rfl rfl rfl rfl (fun _ mem => List.mem_append_left _ mem)
      (fun _ mem => List.mem_append_left _ mem)

theorem setCall_quiet (s : FlowDriverState) (path : FlowCallPath) (change : FlowCall → FlowCall)
    (keeps : ∀ c, (change c).path = c.path ∧ (change c).arrivals = c.arrivals) : Quiet s (s.setCall path change) :=
  Quiet.same rfl rfl rfl rfl (nextNumber_setCall s path change keeps) rfl rfl rfl rfl (fun _ mem => mem)
    (fun _ mem => mem)

theorem own_quiet (s : FlowDriverState) (path : FlowCallPath) (key : Key) : Quiet s (s.own path key) :=
  setCall_quiet s path _ fun _ => ⟨rfl, rfl⟩

theorem ownWaited_quiet (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) :
    Quiet s (s.ownWaited call key) := by
  unfold FlowDriverState.ownWaited
  cases call with
  | none => exact Quiet.refl s
  | some path =>
    dsimp only
    split
    · exact own_quiet s path key
    · exact Quiet.refl s

theorem add_quiet (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) (cancellable : Bool) :
    Quiet s (s.add call key cancellable) := by
  have created : Quiet s (s.created call key cancellable) := by
    unfold FlowDriverState.created
    cases call with
    | none => exact Quiet.refl s
    | some path =>
      dsimp only
      split
      · exact (own_quiet s path key).trans
          (Quiet.same rfl rfl rfl rfl (fun _ => rfl) rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem))
      · exact Quiet.refl s
  exact created.trans (enqueue_quiet _ key)

theorem wait_quiet (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) : Quiet s (s.wait call key).1 := by
  unfold FlowDriverState.wait
  have owned := ownWaited_quiet s call key
  split
  · exact owned
  · have waits : Quiet (s.ownWaited call key) ((s.ownWaited call key).waiting call key) := by
      unfold FlowDriverState.waiting
      cases call <;> exact Quiet.same rfl rfl rfl rfl (fun _ => rfl) rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)
    exact owned.trans (waits.trans (enqueue_quiet _ key))

theorem waited_quiet (s : FlowDriverState) (call : Option FlowCallPath) (stop : Stop) (past : Bool) :
    Quiet s (s.waited call stop past).1 := by
  unfold FlowDriverState.waited
  cases call with
  | none => exact Quiet.refl s
  | some path =>
    dsimp only
    split
    · exact setCall_quiet s path _ fun _ => ⟨rfl, rfl⟩
    · exact Quiet.refl s

/-- What `followUp` does before it raises the questions given: it keeps the result. -/
theorem followUp_kept (replay : List (Key × Nat)) (s : FlowDriverState) (result : FlowResult) :
    ∃ t, Quiet s t ∧ followUp replay s result = t.raiseAsks result.key result.asked := by
  unfold FlowDriverState.followUp
  split
  all_goals refine ⟨_, ?_, rfl⟩
  all_goals exact Quiet.same rfl rfl rfl rfl (fun _ => rfl) rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)

/-- `EmittedRows` that each are one of `s`, as it was or no longer waiting. -/
theorem unwaitRows_kept (s : FlowDriverState) (affected : FlowCallPath → Bool) :
    ∃ g : EmittedRows → EmittedRows, (∀ r, KeptRows s r (g r)) ∧ unwaitRows s.emittedRows affected = s.emittedRows.map g := by
  refine ⟨fun r => if affected r.call then r.unwaited else r, fun r => ?_, rfl⟩
  by_cases its : affected r.call = true
  · simp only [its, ↓reduceIte]
    exact ⟨rfl, rfl, rfl, fun _ calm => Or.inl (unwaited_of r calm)⟩
  · simp only [its, Bool.false_eq_true, ↓reduceIte]
    exact ⟨rfl, rfl, rfl, fun _ _ => Or.inl rfl⟩

/-- `Arrivals` that each are one of `s`, as it was or no longer waiting. -/
theorem unwaitArrivals_kept (made : List Arrivals) (affected : FlowCallPath → Bool) :
    ∃ g : Arrivals → Arrivals, (∀ a, (g a).core = a.core ∧ ((g a).waiting = true → g a = a))
      ∧ unwaitArrivals made affected = made.map g := by
  refine ⟨fun a => if affected a.call then { a with waiting := false } else a, fun a => ?_, rfl⟩
  by_cases its : affected a.call = true
  · simp [its, Arrivals.core]
  · simp [its]

theorem cancelled_quiet (s : FlowDriverState) (call : FlowCallPath) : Quiet s (s.cancelled call) :=
  Quiet.of (unwaitArrivals_kept s.arrivalsMade (· == call)) (unwaitRows_kept s (· == call)) rfl rfl (fun _ => rfl) rfl rfl
    rfl rfl (fun _ mem => mem) (fun _ mem => mem)

theorem cancelTask_quiet (s : FlowDriverState) (key : Key) : Quiet s (s.cancelTask key) := by
  rcases cancelTask_cases s key with ⟨_, eq⟩ | ⟨_, eq⟩ <;> rw [eq]
  all_goals
    exact Quiet.same rfl rfl rfl rfl (fun _ => rfl) rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)

theorem cancelUnwaited_quiet (s : FlowDriverState) (key : Key) : Quiet s (s.cancelUnwaited key) := by
  rcases cancelUnwaited_cases s key with eq | ⟨_, _, _, eq⟩ | ⟨_, _, _, eq⟩ <;> rw [eq]
  · exact Quiet.refl s
  all_goals
    exact Quiet.same rfl rfl rfl rfl (fun _ => rfl) rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)

theorem cancelEach_quiet (s : FlowDriverState) (keys : List Key) :
    Quiet s (keys.foldl FlowDriverState.cancelUnwaited s) := by
  induction keys generalizing s with
  | nil => exact Quiet.refl s
  | cons key rest ih => exact (cancelUnwaited_quiet s key).trans (ih _)

theorem endCall_quiet (s : FlowDriverState) (call : FlowCallPath) (state : FlowCallState) :
    Quiet s (s.endCall call state) := by
  unfold FlowDriverState.endCall
  split
  · exact Quiet.refl s
  · rename_i found _
    by_cases over : (found.state != FlowCallState.running) = true
    · simp only [over, ↓reduceIte]; exact Quiet.refl s
    · simp only [over, Bool.false_eq_true, ↓reduceIte]
      have base : Quiet s { (s.setCall call fun c => { c with state := state }) with
          running := s.running - 1, emittedRows := closeRowsOf s.emittedRows call,
          arrivalsMade := closeArrivalsOf s.arrivalsMade call, asksMade := closeAsksOf s.asksMade call } := by
        refine Quiet.of ⟨fun a => if a.call == call && a.state == .«open» then { a with state := .closed, waiting := false }
          else a, fun a => ?_, rfl⟩ ⟨fun r => if r.call == call && r.state == .«open» then r.shut else r,
          fun r => ?_, rfl⟩ rfl rfl (nextNumber_setCall s call _ fun _ => ⟨rfl, rfl⟩) rfl rfl rfl rfl
          (fun _ mem => mem) (fun _ mem => mem)
        · by_cases its : (a.call == call && a.state == .«open») = true
          · simp only [its, ↓reduceIte]; simp [Arrivals.core]
          · simp only [its, Bool.false_eq_true, ↓reduceIte]; simp
        · by_cases its : (r.call == call && r.state == .«open») = true
          · simp only [its, ↓reduceIte]; exact ⟨rfl, rfl, rfl, fun _ _ => Or.inr rfl⟩
          · simp only [its, Bool.false_eq_true, ↓reduceIte]; exact ⟨rfl, rfl, rfl, fun _ _ => Or.inl rfl⟩
      by_cases closed : (state == FlowCallState.closed) = true
      · simp only [closed, ↓reduceIte]; exact base.trans (cancelEach_quiet _ _)
      · simp only [closed, Bool.false_eq_true, ↓reduceIte]; exact base

theorem ended_quiet (s : FlowDriverState) (call : FlowCallPath) (how : TaskEnd) : Quiet s (s.ended call how).1 := by
  unfold FlowDriverState.ended
  split
  · exact Quiet.refl s
  · split
    · exact Quiet.refl s
    · exact endCall_quiet _ _ _

theorem attach_quiet (s : FlowDriverState) : Quiet s s.attach :=
  Quiet.same rfl rfl rfl rfl (fun _ => rfl) rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)

theorem stuck_quiet (s : FlowDriverState) (ready : Bool) : Quiet s (s.closeStuck ready).1 := by
  unfold FlowDriverState.closeStuck
  split
  · exact Quiet.refl s
  · exact Quiet.of (unwaitArrivals_kept s.arrivalsMade _) (unwaitRows_kept s _) rfl rfl
      (nextNumber_map (fun c => if c.state == .running then { c with closing := true } else c)
        (fun c => by by_cases its : (c.state == .running) = true <;> simp [its]) rfl) rfl rfl rfl rfl
      (fun _ mem => mem) (fun _ mem => mem)

theorem closeEach_quiet (s : FlowDriverState) (paths : List FlowCallPath) :
    Quiet s (paths.foldl (fun s path => s.endCall path .closed) s) := by
  induction paths generalizing s with
  | nil => exact Quiet.refl s
  | cons path rest ih => exact (endCall_quiet s path .closed).trans (ih _)

theorem endStuck_quiet (s : FlowDriverState) (ready : Bool) : Quiet s (s.endStuck ready) := by
  have cleared : Quiet s { s with stuck := [] } :=
    Quiet.same rfl rfl rfl rfl (fun _ => rfl) rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)
  unfold FlowDriverState.endStuck
  split
  · exact cleared
  · exact cleared.trans (closeEach_quiet _ _)

theorem cancelRest_quiet (s : FlowDriverState) : Quiet s s.cancelRest :=
  Quiet.of (unwaitArrivals_kept s.arrivalsMade fun _ => true) (unwaitRows_kept s fun _ => true) rfl rfl
    (nextNumber_map (fun c => if c.state == .running then { c with closing := true } else c)
      (fun c => by by_cases its : (c.state == .running) = true <;> simp [its]) rfl) rfl rfl rfl rfl
    (fun _ mem => mem) (fun _ mem => mem)

theorem closeRest_quiet (s : FlowDriverState) : Quiet s s.closeRest :=
  closeEach_quiet _ _

theorem emitted_quiet (s : FlowDriverState) (key : Key) : Quiet s (s.emitted key) := by
  unfold FlowDriverState.emitted
  split
  · exact Quiet.refl s
  · exact Quiet.same rfl rfl rfl rfl (fun _ => rfl) rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)

theorem iterate_quiet (s : FlowDriverState) (call : FlowCallPath) (key : Key) : Quiet s (s.iterate call key).1 := by
  have owned := ownWaited_quiet s (some call) key
  let made : FlowDriverState :=
    { s.ownWaited (some call) key with
      emittedRows := (s.ownWaited (some call) key).emittedRows
        ++ [{ id := (s.ownWaited (some call) key).emittedIds, key := key, call := call }],
      emittedIds := (s.ownWaited (some call) key).emittedIds + 1 }
  have added : Quiet (s.ownWaited (some call) key) made := by
    refine ⟨⟨rfl, rfl, rfl, fun _ => rfl, fun r mem => ?_, fun r mem => ⟨r, List.mem_append_left _ mem, rfl, rfl⟩,
      Nat.le_succ _, List.prefix_refl _, fun _ mem => mem, fun _ done => done⟩, rfl, rfl, rfl, fun _ mem => mem,
      fun _ mem _ => mem, rfl⟩
    rcases List.mem_append.mp mem with old | new
    · exact Or.inl ⟨r, old, rfl, rfl, rfl, fun _ _ => Or.inl rfl⟩
    · simp only [List.mem_singleton] at new
      subst new
      exact Or.inr (Nat.le_refl _)
  exact owned.trans (added.trans (enqueue_quiet _ key))

/-- What `nextRow` does: nothing; or, of an `EmittedRows` that no `Arrivals` reads, what
`EmittedRows.next` does to it. -/
theorem nextRow_unread (s : FlowDriverState) (call : FlowCallPath) (id : Nat) :
    (s.nextRow call id).1 = s
      ∨ (s.inArrivals id = false ∧ (s.nextRow call id).1 =
        { s with emittedRows := s.emittedRows.map fun r =>
            if r.id == id then (r.next (s.rowsGiven r.key) (s.isDone r.key)).1 else r }) := by
  unfold FlowDriverState.nextRow
  split
  · exact Or.inl rfl
  · split
    · exact Or.inl rfl
    · rename_i refused
      simp only [Bool.or_eq_true, bne_iff_ne, ne_eq, not_or, Decidable.not_not] at refused
      exact Or.inr ⟨by simpa using refused.2, rfl⟩

theorem next_kept (r : EmittedRows) (count : Nat) (over : Bool) :
    (r.next count over).1.id = r.id ∧ (r.next count over).1.key = r.key ∧ (r.next count over).1.call = r.call := by
  unfold EmittedRows.next
  split
  · exact ⟨rfl, rfl, rfl⟩
  · split
    · exact ⟨rfl, rfl, rfl⟩
    · split <;> exact ⟨rfl, rfl, rfl⟩

theorem nextRow_quiet (s : FlowDriverState) (call : FlowCallPath) (id : Nat) : Quiet s (s.nextRow call id).1 := by
  rcases nextRow_unread s call id with eq | ⟨unread, eq⟩ <;> rw [eq]
  · exact Quiet.refl s
  · refine Quiet.of (made_same rfl) ⟨_, fun r => ?_, rfl⟩ rfl rfl (fun _ => rfl) rfl rfl rfl rfl (fun _ mem => mem)
      (fun _ mem => mem)
    by_cases its : (r.id == id) = true
    · simp only [its, ↓reduceIte]
      have kept := next_kept r (s.rowsGiven r.key) (s.isDone r.key)
      refine ⟨kept.1.symm, kept.2.1.symm, kept.2.2.symm, fun read _ => ?_⟩
      rw [beq_iff_eq.mp its, unread] at read
      cases read
    · simp only [its, Bool.false_eq_true, ↓reduceIte]
      exact ⟨rfl, rfl, rfl, fun _ _ => Or.inl rfl⟩

theorem closedRows_quiet (s : FlowDriverState) (id : Nat) : Quiet s (s.closedRows id) := by
  refine Quiet.of (made_same rfl) ⟨fun r => if r.id == id then r.shut else r, fun r => ?_, rfl⟩ rfl rfl (fun _ => rfl)
    rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)
  by_cases its : (r.id == id) = true
  · simp only [its, ↓reduceIte]; exact ⟨rfl, rfl, rfl, fun _ _ => Or.inr rfl⟩
  · simp only [its, Bool.false_eq_true, ↓reduceIte]; exact ⟨rfl, rfl, rfl, fun _ _ => Or.inl rfl⟩

theorem closeRows_quiet (s : FlowDriverState) (id : Nat) : Quiet s (s.closeRows id) := by
  rcases closeRows_cases s id with eq | ⟨_, _, _, _, eq⟩ | ⟨rows, _, _, _, _, _, eq⟩ <;> rw [eq]
  · exact Quiet.refl s
  · exact closedRows_quiet s id
  · exact (closedRows_quiet s id).trans (cancelTask_quiet _ _)

theorem letGo_quiet (s : FlowDriverState) (key : Key) : Quiet s (s.letGo key) := by
  rcases letGo_cases s key with eq | ⟨_, _, eq⟩ <;> rw [eq]
  · exact Quiet.refl s
  · exact cancelTask_quiet s key

theorem letEach_quiet (s : FlowDriverState) (keys : List Key) : Quiet s (keys.foldl FlowDriverState.letGo s) := by
  induction keys generalizing s with
  | nil => exact Quiet.refl s
  | cons key rest ih => exact (letGo_quiet s key).trans (ih _)

theorem closedArrivals_quiet (s : FlowDriverState) (a : Arrivals) : Quiet s (s.closedArrivals a) := by
  refine Quiet.of ⟨fun b => if b.id == a.id then { b with state := .closed, waiting := false } else b, fun b => ?_, rfl⟩
    ⟨fun r => if a.reads r && r.state == .«open» then r.shut else r, fun r => ?_, rfl⟩ rfl rfl (fun _ => rfl) rfl rfl
    rfl rfl (fun _ mem => mem) (fun _ mem => mem)
  · by_cases its : (b.id == a.id) = true
    · simp only [its, ↓reduceIte]; simp [Arrivals.core]
    · simp only [its, Bool.false_eq_true, ↓reduceIte]; simp
  · by_cases its : (a.reads r && r.state == .«open») = true
    · simp only [its, ↓reduceIte]; exact ⟨rfl, rfl, rfl, fun _ _ => Or.inr rfl⟩
    · simp only [its, Bool.false_eq_true, ↓reduceIte]; exact ⟨rfl, rfl, rfl, fun _ _ => Or.inl rfl⟩

theorem closeArrivals_quiet (s : FlowDriverState) (id : Nat) : Quiet s (s.closeArrivals id) := by
  rcases closeArrivals_cases s id with eq | ⟨a, _, _, eq⟩ <;> rw [eq]
  · exact Quiet.refl s
  · exact (closedArrivals_quiet s a).trans (letEach_quiet _ _)

theorem takeNext_quiet (s : FlowDriverState) : Quiet s s.takeNext := by
  unfold FlowDriverState.takeNext
  split <;> exact Quiet.same rfl rfl rfl rfl (fun _ => rfl) rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)


/-! ## The calls that give an item keep what the `Arrivals` depend on -/

/-- A call that changes each `Arrivals` only in whether it is open and whether it waits, each
`EmittedRows` as `KeptRows` allows, gives items after those given, loses no key queued and no result
given, and of what the `Arrivals` depend on nothing else, keeps it. -/
theorem Keeps.of {s t : FlowDriverState}
    (made : ∃ g : Arrivals → Arrivals, (∀ a, (g a).core = a.core) ∧ t.arrivalsMade = s.arrivalsMade.map g)
    (rows : ∃ g : EmittedRows → EmittedRows, (∀ r, KeptRows s r (g r)) ∧ t.emittedRows = s.emittedRows.map g)
    (arrivalsIds : t.arrivalsIds = s.arrivalsIds) (records : t.arrivalRows = s.arrivalRows)
    (numbers : ∀ path, t.nextNumber path = s.nextNumber path) (emittedIds : t.emittedIds = s.emittedIds)
    (gave : s.gave <+: t.gave) (queued : ∀ key ∈ s.queuedKeys, key ∈ t.queuedKeys)
    (done : ∀ key, s.isDone key = true → t.isDone key = true) : Keeps s t := by
  obtain ⟨g, keeps, madeIs⟩ := made
  obtain ⟨f, kept, rowsIs⟩ := rows
  refine ⟨?_, arrivalsIds, records, numbers, ?_, ?_, by rw [emittedIds]; exact Nat.le_refl _, gave, queued, done⟩
  · rw [madeIs, List.map_map]
    exact List.map_congr_left fun a _ => keeps a
  · intro r mem
    rw [rowsIs] at mem
    obtain ⟨old, held, rfl⟩ := List.mem_map.mp mem
    exact Or.inl ⟨old, held, kept old⟩
  · intro old mem
    exact ⟨f old, by rw [rowsIs]; exact List.mem_map_of_mem mem, (kept old).1.symm, (kept old).2.1.symm⟩

/-- `wake` changes each `Arrivals` only in whether it waits, and only so that it waits no more. -/
theorem wake_kept (s : FlowDriverState) (key : Key) :
    ∃ g : Arrivals → Arrivals, (∀ a, (g a).core = a.core ∧ ((g a).waiting = true → g a = a))
      ∧ s.wake key = s.arrivalsMade.map g := by
  refine ⟨fun a => if a.waiting && s.sourceOf a key then { a with waiting := false } else a, fun a => ?_, rfl⟩
  by_cases its : (a.waiting && s.sourceOf a key) = true
  · simp only [its, ↓reduceIte]; simp [Arrivals.core]
  · simp only [its, Bool.false_eq_true, ↓reduceIte]; simp

/-- The run's word that a task started changes no `Arrivals` but in whether it waits. -/
theorem started_quiet (s : FlowDriverState) (key : Key) : Quiet s (s.started key) := by
  obtain ⟨g, keeps, woken⟩ := wake_kept s key
  exact Quiet.of ⟨g, keeps, woken⟩ (rows_same rfl) rfl rfl (fun _ => rfl) rfl rfl rfl rfl (fun _ mem => mem)
    (fun _ mem => mem)

theorem giveRow_keeps (s : FlowDriverState) (key : Key) : Keeps s (s.giveRow key) := by
  obtain ⟨g, keeps, woken⟩ := wake_kept s key
  refine Keeps.of ⟨g, fun a => (keeps a).1, woken⟩ ⟨_, fun r => ?_, rfl⟩ rfl rfl (fun _ => rfl) rfl
    (List.prefix_append _ _) (fun _ mem => mem) (fun _ done => done)
  by_cases its : (r.key == key && r.state == .«open» && r.waiting && r.taken == s.rowsGiven key) = true
  · simp only [its, ↓reduceIte]
    refine ⟨rfl, rfl, rfl, fun _ calm => ?_⟩
    simp only [Bool.and_eq_true, beq_iff_eq] at its
    rw [calm] at its
    cases its.1.2
  · simp only [its, Bool.false_eq_true, ↓reduceIte]
    exact ⟨rfl, rfl, rfl, fun _ _ => Or.inl rfl⟩

theorem got_keeps (s : FlowDriverState) (result : FlowResult) : Keeps s (s.got result) := by
  unfold FlowDriverState.got
  split
  · apply Quiet.toKeeps
    exact Quiet.same rfl rfl rfl rfl (fun _ => rfl) rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)
  · obtain ⟨g, keeps, woken⟩ := wake_kept s result.key
    refine Keeps.of ⟨g, fun a => (keeps a).1, woken⟩ ⟨_, fun r => ?_, rfl⟩ rfl rfl (fun _ => rfl) rfl
      (List.prefix_append _ _) (fun _ mem => mem) (fun key done => ?_)
    · by_cases its : (r.key == result.key && r.state == .«open» && r.waiting) = true
      · simp only [its, ↓reduceIte]
        refine ⟨rfl, rfl, rfl, fun _ calm => ?_⟩
        simp only [Bool.and_eq_true] at its
        rw [calm] at its
        cases its.2
      · simp only [its, Bool.false_eq_true, ↓reduceIte]
        exact ⟨rfl, rfl, rfl, fun _ _ => Or.inl rfl⟩
    · show (s.done.filter (·.key != result.key) ++ [result]).any (·.key == key) = true
      rw [any_done_got]
      simp only [FlowDriverState.isDone] at done
      simp [done]

/-- The run's word that it knows outcomes changes each `Arrivals` only in whether it waits, and only
so that it waits no more. -/
theorem decided_woken (s : FlowDriverState) (handles : List Nat) (known : List (Key × Nat)) :
    ∃ g : Arrivals → Arrivals, (∀ a, (g a).core = a.core ∧ ((g a).waiting = true → g a = a))
      ∧ (s.decided handles known).arrivalsMade = s.arrivalsMade.map g := by
  refine ⟨fun a => if a.waiting && known.any (fun o => a.sources.contains (.outcome o.1 o.2)) then
    { a with waiting := false } else a, fun a => ?_, rfl⟩
  by_cases its : (a.waiting && known.any (fun o => a.sources.contains (.outcome o.1 o.2))) = true
  · simp only [its, ↓reduceIte]; simp [Arrivals.core]
  · simp only [its, Bool.false_eq_true, ↓reduceIte]; simp

/-- It gives outcomes after the items given, and keeps the rest of what the `Arrivals` depend on. -/
theorem decided_keeps (s : FlowDriverState) (handles : List Nat) (known : List (Key × Nat)) :
    Keeps s (s.decided handles known) := by
  obtain ⟨g, keeps, woken⟩ := decided_woken s handles known
  exact Keeps.of ⟨g, fun a => (keeps a).1, woken⟩ (rows_same rfl) rfl rfl (fun _ => rfl) rfl
    (List.prefix_append _ _) (fun _ mem => mem) (fun _ done => done)

/-- A raise of the questions given changes each `Arrivals` only in whether it waits, and only so
that it waits no more. -/
theorem raiseAsks_woken (s : FlowDriverState) (key : Key) (count : Nat) :
    ∃ g : Arrivals → Arrivals, (∀ a, (g a).core = a.core ∧ ((g a).waiting = true → g a = a))
      ∧ (s.raiseAsks key count).arrivalsMade = s.arrivalsMade.map g := by
  by_cases fewer : count ≤ s.asksGivenOf key
  · exact made_same (by simp [FlowDriverState.raiseAsks, fewer])
  · obtain ⟨g, keeps, woken⟩ := wake_kept s key
    exact ⟨g, keeps, by simp only [FlowDriverState.raiseAsks, fewer, ↓reduceIte]; exact woken⟩

/-- The items of the questions given are given after the items given. -/
theorem raiseAsks_gave (s : FlowDriverState) (key : Key) (count : Nat) :
    ∃ more, (s.raiseAsks key count).gave = s.gave ++ more ∧ ∀ item ∈ more, item.counted = false := by
  by_cases fewer : count ≤ s.asksGivenOf key
  · exact ⟨[], by simp [FlowDriverState.raiseAsks, fewer], nofun⟩
  · refine ⟨askItems key (s.asksGivenOf key) (count - s.asksGivenOf key),
      by simp only [FlowDriverState.raiseAsks, fewer, ↓reduceIte], fun item mem => ?_⟩
    obtain ⟨n, _, rfl⟩ := List.mem_map.mp mem
    rfl

theorem raiseAsks_keeps (s : FlowDriverState) (key : Key) (count : Nat) : Keeps s (s.raiseAsks key count) := by
  obtain ⟨g, keeps, woken⟩ := raiseAsks_woken s key count
  obtain ⟨more, gave, _⟩ := raiseAsks_gave s key count
  exact Keeps.of ⟨g, fun a => (keeps a).1, woken⟩ (rows_same rfl) rfl rfl (fun _ => rfl) rfl
    (by rw [gave]; exact List.prefix_append _ _) (fun _ mem => mem) (fun _ done => done)

theorem followUp_keeps (replay : List (Key × Nat)) (s : FlowDriverState) (result : FlowResult) :
    Keeps s (followUp replay s result) := by
  obtain ⟨t, quiet, eq⟩ := followUp_kept replay s result
  rw [eq]
  exact quiet.toKeeps.trans (raiseAsks_keeps t _ _)

/-- A question given is given as a raise of the questions given, and noted answered or not. -/
theorem asked_eq (s : FlowDriverState) (key : Key) :
    (s.asked key).1 = { (if s.isDone key then s else s.raiseAsks key (s.asksGivenOf key + 1)) with
      answered := (s.asked key).1.answered } := by
  unfold FlowDriverState.asked
  cases s.isDone key <;> rfl

theorem asked_keeps (s : FlowDriverState) (key : Key) : Keeps s (s.asked key).1 := by
  rw [asked_eq]
  split
  · refine (AsksOnly.quiet ?_).toKeeps; rfl
  · refine (raiseAsks_keeps s key (s.asksGivenOf key + 1)).trans (AsksOnly.quiet ?_).toKeeps; rfl

/-- A give of deadlines changes each `Arrivals` only in whether it waits, and only so that it waits
no more. -/
theorem due_woken (s : FlowDriverState) (ds : List Deadline) (reading : Option Time) :
    ∃ g : Arrivals → Arrivals, (∀ a, (g a).core = a.core ∧ ((g a).waiting = true → g a = a))
      ∧ (s.due ds reading).arrivalsMade = s.arrivalsMade.map g := by
  refine ⟨fun a => if a.waiting && ds.any (fun d => a.sources.contains d.source) then
    { a with waiting := false } else a, fun a => ?_, rfl⟩
  by_cases its : (a.waiting && ds.any (fun d => a.sources.contains d.source)) = true
  · simp only [its, ↓reduceIte]; simp [Arrivals.core]
  · simp only [its, Bool.false_eq_true, ↓reduceIte]; simp

theorem due_keeps (s : FlowDriverState) (ds : List Deadline) (reading : Option Time) : Keeps s (s.due ds reading) := by
  obtain ⟨g, keeps, woken⟩ := due_woken s ds reading
  exact Keeps.of ⟨g, fun a => (keeps a).1, woken⟩ (rows_same rfl) rfl rfl (fun _ => rfl) rfl
    (List.prefix_append _ _) (fun _ mem => mem) (fun _ done => done)

/-- A deadline flow code makes changes no `Arrivals` and gives nothing. -/
theorem deadline_quiet (s : FlowDriverState) (call : FlowCallPath) (time : Time) (fresh : Bool) :
    Quiet s (s.deadline call time fresh).1 := by
  unfold FlowDriverState.deadline
  split
  · exact Quiet.refl s
  · exact (setCall_quiet s call (fun c => { c with deadlines := c.deadlines + 1 }) fun _ => ⟨rfl, rfl⟩).trans
      (Quiet.same rfl rfl rfl rfl (fun _ => rfl) rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem))

theorem give_keeps (s : FlowDriverState) : Keeps s s.give.1 := by
  rcases give_cases s with ⟨key, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨result, _, _, _, _, eq⟩ | ⟨result, _, _, _, eq⟩
    <;> rw [eq]
  · exact (Quiet.same (s := s) (t := { s with emittedKept := rest }) rfl rfl rfl rfl (fun _ => rfl) rfl rfl rfl rfl
      (fun _ mem => mem) (fun _ mem => mem)).toKeeps.trans (giveRow_keeps _ key)
  · exact Keeps.refl s
  · exact giveRow_keeps s result.key
  · exact (takeNext_quiet s).toKeeps.trans (got_keeps _ result)

/-! ## What holds of each `Arrivals` -/

/-- What holds of one `Arrivals` `a` in a record the driver reaches. While the driver recorded no
row of it, it gave the record's first items (`inRecord`), and while it follows its record, the
driver recorded none (`following`). Each item it gave was given to the flow code, is of one of its
sources, and it gave none twice. Each `EmittedRows` it reads is one its flow call created, no read
waits on it, and the rows of its task `a` gave are the last rows it got, in order (`read`); `a`
reads one `EmittedRows` of a task at most. Its sources are `EmittedRows` the driver holds, and its
number is below the number of the next `Arrivals` of its flow call. -/
structure ArrivalAgree (s : FlowDriverState) (a : Arrivals) : Prop where
  inRecord : s.wrote a = false → a.taken <+: a.oracle
  following : a.follows = true → s.wrote a = false
  given : ∀ item ∈ a.taken, item ∈ s.gave
  results : ∀ item ∈ a.taken, item.row = none → item.source ∈ a.sources
  rows : ∀ item ∈ a.taken, item.row.isSome = true → s.readsOf a item.key = true
  once : a.taken.Nodup
  read : ∀ r ∈ s.emittedRows, a.reads r = true →
    r.call = a.call ∧ r.waiting = false ∧ rowNumbers r.key a.taken <:+ List.range r.taken
  single : ∀ r ∈ s.emittedRows, ∀ r' ∈ s.emittedRows, a.reads r = true → a.reads r' = true → r.key = r'.key →
    r.id = r'.id
  sourced : ∀ id, ArrivalSource.rows id ∈ a.sources → ∃ r ∈ s.emittedRows, r.id = id
  rowIds : ∀ id, ArrivalSource.rows id ∈ a.sources → id < s.emittedIds
  number : a.number < s.nextNumber a.call

/-- The `Arrivals` of a record agree: each does (`ArrivalAgree`); their ids are 0, 1, … in the order
flow code created them; one `EmittedRows` is read by one `Arrivals` at most; no two have one flow
call and one number; each row the driver recorded is of one of them; and what a reader reads of the
record of each, from the record it was given and the rows the driver recorded, is what it gave once
the driver recorded a row of it, and its record before. -/
structure ArrivalsAgree (s : FlowDriverState) : Prop where
  each : ∀ a ∈ s.arrivalsMade, ArrivalAgree s a
  ids : s.arrivalsMade.map (·.id) = List.range s.arrivalsIds
  readOnce : ∀ a ∈ s.arrivalsMade, ∀ b ∈ s.arrivalsMade, ∀ id, ArrivalSource.rows id ∈ a.sources →
    ArrivalSource.rows id ∈ b.sources → a.id = b.id
  distinct : s.arrivalsMade.Pairwise fun a b => a.call ≠ b.call ∨ a.number ≠ b.number
  rowsOf : ∀ row ∈ s.arrivalRows, ∃ a ∈ s.arrivalsMade, row.call = a.call.id ∧ row.arrivals = a.number
  record : ∀ a ∈ s.arrivalsMade,
    recordAfter a.oracle s.arrivalRows.reverse a.call.id a.number = if s.wrote a then a.taken else a.oracle

/-- Every item given to the flow code is in `gave`, and only those: a row, once that many rows of its
task were given, and a result, once it was given. -/
def GaveAgree (s : FlowDriverState) : Prop :=
  ∀ item, item ∈ s.gave ↔ s.givenItem item = true

theorem core_eq {a b : Arrivals} (same : a.core = b.core) :
    a.id = b.id ∧ a.call = b.call ∧ a.number = b.number ∧ a.sources = b.sources ∧ a.taken = b.taken
      ∧ a.oracle = b.oracle ∧ a.follows = b.follows ∧ a.marks = b.marks := by
  simp only [Arrivals.core, Prod.mk.injEq] at same
  exact same

/-- Of two lists of `Arrivals` with the same cores, each of one has one of the other with its core. -/
theorem core_mem {as bs : List Arrivals} (cores : bs.map (·.core) = as.map (·.core)) {b : Arrivals} (mem : b ∈ bs) :
    ∃ a ∈ as, a.core = b.core := by
  have listed : b.core ∈ as.map (·.core) := cores ▸ List.mem_map_of_mem mem
  exact List.mem_map.mp listed

theorem reads_of {a b : Arrivals} (sources : a.sources = b.sources) (r : EmittedRows) : a.reads r = b.reads r := by
  simp [Arrivals.reads, sources]

theorem wrote_keeps {s t : FlowDriverState} (keeps : Keeps s t) {a b : Arrivals} (call : a.call = b.call)
    (number : a.number = b.number) : t.wrote a = s.wrote b := by
  simp [FlowDriverState.wrote, keeps.records, call, number]

/-- A call that keeps what the `Arrivals` depend on keeps each agreeing. -/
theorem ArrivalAgree.keeps {s t : FlowDriverState} (keeps : Keeps s t) {a b : Arrivals} (held : a ∈ s.arrivalsMade)
    (h : ArrivalAgree s a) (same : b.core = a.core) : ArrivalAgree t b := by
  obtain ⟨_, call, number, sources, taken, oracle, follows, _⟩ := core_eq same
  have wrote : t.wrote b = s.wrote a := wrote_keeps keeps call number
  have readsOf : ∀ key, s.readsOf a key = true → t.readsOf b key = true := by
    intro key has
    obtain ⟨old, held, its⟩ := List.any_eq_true.mp has
    obtain ⟨r, rHeld, rId, rKey⟩ := keeps.rowsKept old held
    refine List.any_eq_true.mpr ⟨r, rHeld, ?_⟩
    simp only [Bool.and_eq_true, beq_iff_eq] at its ⊢
    exact ⟨by rw [reads_of sources]; simpa [Arrivals.reads, rId] using its.1, rKey.trans its.2⟩
  /- Each `EmittedRows` that `b` reads in `t` is one that `a` reads in `s`, as it was or closed. -/
  have from_ : ∀ r ∈ t.emittedRows, b.reads r = true →
      ∃ old ∈ s.emittedRows, a.reads old = true ∧ old.id = r.id ∧ old.key = r.key ∧ old.call = r.call
        ∧ r.taken = old.taken ∧ r.waiting = false := by
    intro r mem reads
    have readsA : a.reads r = true := by rw [← reads_of sources]; exact reads
    rcases keeps.rowsFrom r mem with ⟨old, oldHeld, kept⟩ | fresh
    · have readsOld : a.reads old = true := by simpa [Arrivals.reads, kept.1] using readsA
      obtain ⟨_, calm, _⟩ := h.read old oldHeld readsOld
      have inA : s.inArrivals old.id = true := List.any_eq_true.mpr ⟨a, held, readsOld⟩
      rcases kept.2.2.2 inA calm with same | shut
      · subst same; exact ⟨r, oldHeld, readsOld, rfl, rfl, rfl, rfl, calm⟩
      · subst shut; exact ⟨old, oldHeld, readsOld, rfl, rfl, rfl, rfl, rfl⟩
    · have below := h.rowIds r.id (by simpa [Arrivals.reads] using readsA)
      omega
  refine ⟨fun none => ?_, fun follows' => ?_, fun item mem => ?_, fun item mem => ?_, fun item mem => ?_, ?_,
    fun r mem reads => ?_, fun r mem r' mem' reads reads' key => ?_, fun id mem => ?_, fun id mem => ?_, ?_⟩
  · rw [taken, oracle]; exact h.inRecord (wrote ▸ none)
  · rw [wrote]; exact h.following (follows ▸ follows')
  · exact keeps.gave.subset (h.given item (taken ▸ mem))
  · intro none; rw [sources]; exact h.results item (taken ▸ mem) none
  · intro some; exact readsOf _ (h.rows item (taken ▸ mem) some)
  · rw [taken]; exact h.once
  · obtain ⟨old, oldHeld, readsOld, _, key, call', takenIs, calm⟩ := from_ r mem reads
    obtain ⟨callIs, _, inOrder⟩ := h.read old oldHeld readsOld
    refine ⟨by rw [← call', callIs, call], calm, ?_⟩
    rw [taken, takenIs, ← key]
    exact inOrder
  · obtain ⟨old, oldHeld, readsOld, id, keyIs, _, _, _⟩ := from_ r mem reads
    obtain ⟨old', oldHeld', readsOld', id', keyIs', _, _, _⟩ := from_ r' mem' reads'
    rw [← id, ← id']
    exact h.single old oldHeld old' oldHeld' readsOld readsOld' (by rw [keyIs, keyIs', key])
  · obtain ⟨old, oldHeld, its⟩ := h.sourced id (sources ▸ mem)
    obtain ⟨r, rHeld, rId, _⟩ := keeps.rowsKept old oldHeld
    exact ⟨r, rHeld, rId.trans its⟩
  · exact Nat.lt_of_lt_of_le (h.rowIds id (sources ▸ mem)) keeps.emittedIds
  · rw [keeps.numbers, number, call]; exact h.number


/-- A call that keeps what the `Arrivals` depend on keeps them agreeing. -/
theorem ArrivalsAgree.keeps {s t : FlowDriverState} (keeps : Keeps s t) (h : ArrivalsAgree s) : ArrivalsAgree t := by
  refine ⟨fun b mem => ?_, ?_, fun a mem b mem' id ra rb => ?_, ?_, fun row mem => ?_, fun b mem => ?_⟩
  · obtain ⟨a, held, same⟩ := core_mem keeps.cores mem
    exact (h.each a held).keeps keeps held same.symm
  · have ids : ∀ (made : List Arrivals), made.map (·.id) = (made.map (·.core)).map (·.1) := fun made => by
      rw [List.map_map]; rfl
    rw [ids, keeps.cores, ← ids, keeps.arrivalsIds]
    exact h.ids
  · obtain ⟨a₀, held, same⟩ := core_mem keeps.cores mem
    obtain ⟨b₀, held', same'⟩ := core_mem keeps.cores mem'
    have ea := core_eq same
    have eb := core_eq same'
    rw [← ea.1, ← eb.1]
    exact h.readOnce a₀ held b₀ held' id (ea.2.2.2.1 ▸ ra) (eb.2.2.2.1 ▸ rb)
  · have pairs : ∀ (made : List Arrivals), made.Pairwise (fun a b => a.call ≠ b.call ∨ a.number ≠ b.number)
        ↔ (made.map (·.core)).Pairwise fun x y => x.2.1 ≠ y.2.1 ∨ x.2.2.1 ≠ y.2.2.1 := fun made => by
      rw [List.pairwise_map]; rfl
    rw [pairs, keeps.cores, ← pairs]
    exact h.distinct
  · rw [keeps.records] at mem
    obtain ⟨a, held, call, number⟩ := h.rowsOf row mem
    obtain ⟨b, held', same⟩ := core_mem keeps.cores.symm held
    have eb := core_eq same
    exact ⟨b, held', by rw [call, eb.2.1], by rw [number, eb.2.2.1]⟩
  · obtain ⟨a, held, same⟩ := core_mem keeps.cores mem
    obtain ⟨_, call, number, _, taken, oracle, _⟩ := core_eq same
    rw [keeps.records, ← call, ← number, ← oracle, ← taken, wrote_keeps keeps call.symm number.symm]
    exact h.record a held

theorem GaveAgree.same {s t : FlowDriverState} (h : GaveAgree s) (gave : t.gave = s.gave) (done : t.done = s.done)
    (given : t.emittedGiven = s.emittedGiven) : GaveAgree t := by
  intro item
  have givenItem : t.givenItem item = s.givenItem item := by
    unfold FlowDriverState.givenItem FlowDriverState.rowsGiven FlowDriverState.isDone
    rw [done, given, gave]
  rw [gave, givenItem]
  exact h item

theorem GaveAgree.quiet {s t : FlowDriverState} (h : GaveAgree s) (quiet : Quiet s t) : GaveAgree t :=
  h.same quiet.sameGave quiet.sameDone quiet.given

/-- An item that is not counted, an outcome, a question or a deadline, is given once the driver holds
it in `gave`. -/
theorem givenItem_uncounted (s : FlowDriverState) {item : ArrivalItem} (c : item.counted = false) :
    s.givenItem item = s.gave.contains item := by
  unfold FlowDriverState.givenItem; rw [c]; rfl

/-- An outcome is given once the driver holds it in `gave`. -/
theorem givenItem_notice (s : FlowDriverState) {item : ArrivalItem} {place : Nat} (is : item.notice = some place) :
    s.givenItem item = s.gave.contains item :=
  givenItem_uncounted s (by simp [ArrivalItem.counted, is])

/-- A row or a result is given as the driver counts it. -/
theorem givenItem_counted (s : FlowDriverState) {item : ArrivalItem} (c : item.counted = true) :
    s.givenItem item = match item.row with
      | some n => decide (n < s.rowsGiven item.key)
      | none => s.isDone item.key := by
  unfold FlowDriverState.givenItem; rw [c]; rfl

/-- An item that is counted has no notice, no question and no deadline. -/
theorem counted_fields {item : ArrivalItem} (c : item.counted = true) :
    item.notice = none ∧ item.ask = none ∧ item.deadline = none := by
  simp only [ArrivalItem.counted, Bool.and_eq_true, Option.isNone_iff_eq_none] at c
  exact ⟨c.1.1, c.1.2, c.2⟩

/-- A record whose `gave` is that of `s` and more items, none of them counted, and that gives the
rows and the results `s` gives, agrees as `s` does. -/
theorem GaveAgree.outcomes {s t : FlowDriverState} (h : GaveAgree s) (more : List ArrivalItem)
    (gave : t.gave = s.gave ++ more) (outcomes : ∀ item ∈ more, item.counted = false) (done : t.done = s.done)
    (given : t.emittedGiven = s.emittedGiven) : GaveAgree t := by
  intro item
  cases c : item.counted
  · rw [givenItem_uncounted t c]
    simp
  · have same : t.givenItem item = s.givenItem item := by
      rw [givenItem_counted t c, givenItem_counted s c]
      unfold FlowDriverState.rowsGiven FlowDriverState.isDone
      rw [done, given]
    rw [same, ← h item, gave, List.mem_append]
    constructor
    · rintro (old | new)
      · exact old
      · rw [outcomes item new] at c; cases c
    · exact .inl

theorem GaveAgree.giveRow {s : FlowDriverState} (h : GaveAgree s) (key : Key) : GaveAgree (s.giveRow key) := by
  intro item
  have rows := rowsGiven_giveRow s key item.key
  show item ∈ s.gave ++ [{ key := key, row := some (s.rowsGiven key) }] ↔ (s.giveRow key).givenItem item = true
  cases c : item.counted
  · rw [givenItem_uncounted (s.giveRow key) c]
    show _ ↔ (s.gave ++ [({ key := key, row := some (s.rowsGiven key) } : ArrivalItem)]).contains _ = true
    simp
  · rw [List.mem_append, List.mem_singleton, h _, givenItem_counted s c, givenItem_counted (s.giveRow key) c]
    obtain ⟨notice, ask, deadline⟩ := counted_fields c
    obtain ⟨itemKey, itemRow, itemNotice, itemAsk, itemDeadline⟩ := item
    simp only at notice ask deadline rows ⊢
    subst notice ask deadline
    cases itemRow with
    | none =>
      have : (s.giveRow key).isDone itemKey = s.isDone itemKey := rfl
      simp only [this]
      constructor
      · rintro (given | same)
        · exact given
        · simp at same
      · intro done; exact Or.inl done
    | some n =>
      simp only [decide_eq_true_eq] at rows ⊢
      rw [rows]
      constructor
      · rintro (below | same)
        · split
          · rename_i its; subst its; omega
          · exact below
        · simp only [ArrivalItem.mk.injEq, Option.some.injEq] at same
          obtain ⟨rfl, rfl, -⟩ := same
          simp
      · intro below
        by_cases its : itemKey = key
        · subst its
          rw [ite_eq_left rfl] at below
          by_cases at_ : n = s.rowsGiven itemKey
          · exact Or.inr (by rw [at_])
          · exact Or.inl (by omega)
        · rw [ite_eq_right its] at below; exact Or.inl below

theorem GaveAgree.got {s : FlowDriverState} (h : GaveAgree s) (result : FlowResult) : GaveAgree (s.got result) := by
  unfold FlowDriverState.got
  split
  · exact h.same rfl rfl rfl
  · intro item
    show item ∈ s.gave ++ [{ key := result.key }] ↔ _
    cases c : item.counted
    · rw [givenItem_uncounted _ c]
      simp
    · rw [List.mem_append, List.mem_singleton, h item, givenItem_counted _ c, givenItem_counted _ c]
      cases row : item.row with
      | none =>
        show s.isDone item.key = true ∨ item = { key := result.key }
          ↔ (s.done.filter (·.key != result.key) ++ [result]).any (·.key == item.key) = true
        rw [any_done_got]
        simp only [FlowDriverState.isDone, Bool.or_eq_true, beq_iff_eq]
        obtain ⟨notice, ask, deadline⟩ := counted_fields c
        constructor
        · rintro (done | same)
          · exact Or.inl done
          · exact Or.inr (by rw [same])
        · rintro (done | same)
          · exact Or.inl done
          · refine Or.inr ?_
            obtain ⟨k, r, n, q, d⟩ := item
            simp only at row notice ask deadline same
            subst row notice ask deadline same
            rfl
      | some n =>
        constructor
        · rintro (given | same)
          · exact given
          · rw [same] at row; cases row
        · intro given; exact Or.inl given

/-- The run's word that it knows outcomes gives outcomes, and keeps the items given agreeing. -/
theorem GaveAgree.decided {s : FlowDriverState} (h : GaveAgree s) (handles : List Nat) (known : List (Key × Nat)) :
    GaveAgree (s.decided handles known) := by
  refine h.outcomes (s.freshOutcomes known) rfl (fun item mem => ?_) rfl rfl
  obtain ⟨inMap, _⟩ := List.mem_filter.mp mem
  obtain ⟨o, _, rfl⟩ := List.mem_map.mp inMap
  rfl

/-- A raise of the questions given gives questions, and keeps the items given agreeing. -/
theorem GaveAgree.raiseAsks {s : FlowDriverState} (h : GaveAgree s) (key : Key) (count : Nat) :
    GaveAgree (s.raiseAsks key count) := by
  obtain ⟨more, gave, uncounted⟩ := raiseAsks_gave s key count
  exact h.outcomes more gave uncounted rfl rfl

theorem GaveAgree.asked {s : FlowDriverState} (h : GaveAgree s) (key : Key) : GaveAgree (s.asked key).1 := by
  rw [asked_eq]
  split
  · exact h.same rfl rfl rfl
  · exact (h.raiseAsks key _).same rfl rfl rfl

/-- A give of deadlines gives deadlines, and keeps the items given agreeing. -/
theorem GaveAgree.due {s : FlowDriverState} (h : GaveAgree s) (ds : List Deadline) (reading : Option Time) :
    GaveAgree (s.due ds reading) := by
  refine h.outcomes (ds.map (·.item)) rfl (fun item mem => ?_) rfl rfl
  obtain ⟨d, _, rfl⟩ := List.mem_map.mp mem
  rfl

theorem GaveAgree.give {s : FlowDriverState} (h : GaveAgree s) : GaveAgree s.give.1 := by
  rcases give_cases s with ⟨key, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨result, _, _, _, _, eq⟩ | ⟨result, _, _, _, eq⟩
    <;> rw [eq]
  · exact (h.same (t := { s with emittedKept := rest }) rfl rfl rfl).giveRow key
  · exact h
  · exact h.giveRow result.key
  · exact (h.quiet (takeNext_quiet s)).got result

/-! ## A new `Arrivals` -/

/-- The flow call that creates an `Arrivals` counts one more. -/
theorem nextNumber_openArrivals (s : FlowDriverState) {call : FlowCallPath} {found : FlowCall}
    (is : s.callOf call = some found) (oracle : List ArrivalItem) (marks : List (Option ArrivalMark)) (path : FlowCallPath) :
    (s.openArrivals call oracle marks found.arrivals).nextNumber path
      = if path = call then found.arrivals + 1 else s.nextNumber path := by
  unfold FlowDriverState.nextNumber FlowDriverState.openArrivals FlowDriverState.callOf FlowDriverState.setCall
  dsimp only
  rw [List.find?_map]
  have same : ((fun c : FlowCall => c.path == path)
      ∘ fun c => if c.path == call then { c with arrivals := c.arrivals + 1 } else c) = fun c => c.path == path :=
    funext fun c => by
      simp only [Function.comp]
      split <;> rfl
  rw [same]
  unfold FlowDriverState.callOf at is
  by_cases here : path = call
  · subst here
    rw [is, ite_eq_left rfl]
    have its := List.find?_some is
    simp [beq_iff_eq.mp its]
  · rw [ite_eq_right here]
    cases found' : s.calls.find? (·.path == path) with
    | none => rfl
    | some c =>
      have its : c.path = path := by have := List.find?_some found'; simpa using this
      have other : c.path ≠ call := by rw [its]; exact here
      simp [other]

theorem nextNumber_found {s : FlowDriverState} {call : FlowCallPath} {found : FlowCall} (is : s.callOf call = some found) :
    s.nextNumber call = found.arrivals := by
  simp [FlowDriverState.nextNumber, is]

/-- A new `Arrivals` keeps them agreeing: it gave nothing, reads nothing, and its flow call and
number are those of no other, so the driver recorded no row of it. -/
theorem ArrivalsAgree.openArrivals {s : FlowDriverState} (h : ArrivalsAgree s) {call : FlowCallPath}
    {found : FlowCall} (is : s.callOf call = some found) (oracle : List ArrivalItem) (marks : List (Option ArrivalMark)) :
    ArrivalsAgree (s.openArrivals call oracle marks found.arrivals) := by
  have numbers := nextNumber_openArrivals s is oracle marks
  have grows : ∀ path, s.nextNumber path ≤ (s.openArrivals call oracle marks found.arrivals).nextNumber path := by
    intro path
    rw [numbers]
    split
    · rename_i here; subst here; rw [nextNumber_found is]; omega
    · exact Nat.le_refl _
  let a₀ : Arrivals := { id := s.arrivalsIds, call := call, number := found.arrivals, oracle := oracle, marks := marks }
  have unwritten : ∀ row ∈ s.arrivalRows, ¬(row.call = call.id ∧ row.arrivals = found.arrivals) := by
    rintro row mem ⟨callIs, numberIs⟩
    obtain ⟨b, held, bCall, bNumber⟩ := h.rowsOf row mem
    have sameCall : b.call = call := FlowCallPath.id_inj (bCall.symm.trans callIs)
    have below := (h.each b held).number
    rw [sameCall, nextNumber_found is, ← bNumber, numberIs] at below
    omega
  have wroteNone : (s.openArrivals call oracle marks found.arrivals).wrote a₀ = false := by
    show (s.arrivalRows.any fun row => row.call == call.id && row.arrivals == found.arrivals) = false
    refine List.any_eq_false.mpr fun row mem its => unwritten row mem ?_
    simpa using its
  refine ⟨fun a mem => ?_, ?_, fun a mem b mem' id ra rb => ?_, ?_, fun row mem => ?_, fun a mem => ?_⟩
  · rcases List.mem_append.mp mem with old | new
    · have agree := h.each a old
      exact { agree with number := Nat.lt_of_lt_of_le agree.number (grows a.call) }
    · simp only [List.mem_singleton] at new
      subst new
      refine ⟨fun _ => List.nil_prefix, fun _ => wroteNone, nofun, nofun, nofun, List.nodup_nil, ?_, ?_, nofun, nofun, ?_⟩
      · intro r _ reads; simp [Arrivals.reads] at reads
      · intro r _ _ _ reads; simp [Arrivals.reads] at reads
      · show found.arrivals < (s.openArrivals call oracle marks found.arrivals).nextNumber call
        rw [numbers, ite_eq_left rfl]; omega
  · show (s.arrivalsMade ++ [a₀]).map (·.id) = List.range (s.arrivalsIds + 1)
    rw [List.map_append, h.ids, List.range_succ]
    rfl
  · rcases List.mem_append.mp mem with old | new
    · rcases List.mem_append.mp mem' with old' | new'
      · exact h.readOnce a old b old' id ra rb
      · simp only [List.mem_singleton] at new'; subst new'; cases rb
    · simp only [List.mem_singleton] at new; subst new; cases ra
  · show (s.arrivalsMade ++ [a₀]).Pairwise _
    refine List.pairwise_append.mpr ⟨h.distinct, List.pairwise_singleton _ _, fun a mem b mem' => ?_⟩
    simp only [List.mem_singleton] at mem'
    subst mem'
    by_cases same : a.call = call
    · refine Or.inr fun numberIs => ?_
      have below := (h.each a mem).number
      rw [same, nextNumber_found is, numberIs] at below
      exact Nat.lt_irrefl _ below
    · exact Or.inl same
  · obtain ⟨a, held, call', number⟩ := h.rowsOf row mem
    exact ⟨a, List.mem_append_left _ held, call', number⟩
  · rcases List.mem_append.mp mem with old | new
    · exact h.record a old
    · simp only [List.mem_singleton] at new
      subst new
      rw [wroteNone, ite_eq_right Bool.false_ne_true]
      exact recordAfter_none oracle _ _ _ fun row mem => unwritten row (List.mem_reverse.mp mem)

/-! ## A source joins an `Arrivals` -/

/-- Of a list whose members differ in `f`, two with one value of `f` are one. -/
theorem same_of_pairwise {α β : Type} {f : α → β} {l : List α} (distinct : l.Pairwise fun a b => f a ≠ f b)
    {a b : α} (ma : a ∈ l) (mb : b ∈ l) (same : f a = f b) : a = b := by
  induction l with
  | nil => cases ma
  | cons first rest ih =>
    obtain ⟨apart, distinctRest⟩ := List.pairwise_cons.mp distinct
    rcases List.mem_cons.mp ma with rfl | ma'
    · rcases List.mem_cons.mp mb with rfl | mb'
      · rfl
      · exact absurd same (apart b mb')
    · rcases List.mem_cons.mp mb with rfl | mb'
      · exact absurd same.symm (apart a ma')
      · exact ih distinctRest ma' mb'

/-- No two `Arrivals` have one id. -/
theorem ArrivalsAgree.same_id {s : FlowDriverState} (h : ArrivalsAgree s) {a b : Arrivals} (ma : a ∈ s.arrivalsMade)
    (mb : b ∈ s.arrivalsMade) (same : a.id = b.id) : a = b := by
  have nodup : (s.arrivalsMade.map (·.id)).Nodup := by rw [h.ids]; exact List.nodup_range
  exact same_of_pairwise (List.pairwise_map.mp nodup) ma mb same

/-- The rows of a task that `a` gave are none, when it reads no `EmittedRows` of that task. -/
theorem rowNumbers_unread {s : FlowDriverState} {a : Arrivals} (h : ArrivalAgree s a) {key : Key}
    (unread : s.readsOf a key = false) : rowNumbers key a.taken = [] := by
  unfold rowNumbers
  refine List.filterMap_eq_nil_iff.mpr fun item mem => ?_
  by_cases its : (item.key == key) = true
  · rw [ite_eq_left its]
    cases row : item.row with
    | none => rfl
    | some n =>
      have reads := h.rows item mem (by simp [row])
      rw [beq_iff_eq.mp its, unread] at reads
      cases reads
  · rw [ite_eq_right its]


theorem arrivalsOf_mem {s : FlowDriverState} {id : Nat} {a : Arrivals} (found : s.arrivalsOf id = some a) :
    a ∈ s.arrivalsMade ∧ a.id = id := by
  unfold FlowDriverState.arrivalsOf at found
  exact ⟨List.mem_of_find?_eq_some found, by simpa using List.find?_some found⟩

theorem find_rows {s : FlowDriverState} {id : Nat} {rows : EmittedRows} (found : s.emittedRows.find? (·.id == id) = some rows) :
    rows ∈ s.emittedRows ∧ rows.id = id :=
  ⟨List.mem_of_find?_eq_some found, by simpa using List.find?_some found⟩

/-- What a row source that may join `a` is: an `EmittedRows` the driver holds, of the flow call of
`a`, that no `Arrivals` reads, on which no read waits, and of a task of which `a` reads no rows. -/
theorem fits_rows {s : FlowDriverState} {a : Arrivals} {id : Nat} (fits : s.fits a (.rows id) = true) :
    ∃ rows, s.emittedRows.find? (·.id == id) = some rows ∧ rows.call = a.call ∧ s.inArrivals id = false
      ∧ rows.waiting = false ∧ s.readsOf a rows.key = false := by
  simp only [FlowDriverState.fits] at fits
  cases found : s.emittedRows.find? (·.id == id) with
  | none => rw [found] at fits; cases fits
  | some rows =>
    rw [found] at fits
    simp only [Bool.and_eq_true, beq_iff_eq, Bool.not_eq_true'] at fits
    exact ⟨rows, rfl, fits.1.1.1, fits.1.1.2, fits.1.2, fits.2⟩

theorem reads_joined (a : Arrivals) (source : ArrivalSource) (r : EmittedRows) :
    ({ a with sources := a.sources ++ [source] } : Arrivals).reads r = true ↔ (a.reads r = true ∨ source = .rows r.id) := by
  unfold Arrivals.reads
  rw [List.contains_iff_mem, List.contains_iff_mem, List.mem_append, List.mem_singleton]
  exact or_congr_right ⟨Eq.symm, Eq.symm⟩

/-- A source that may join an `Arrivals` keeps them agreeing: the `EmittedRows` of a row source is
one of its own flow call that nothing else reads, and of whose task it gave no row yet. -/
theorem ArrivalsAgree.joined {s : FlowDriverState} (h : ArrivalsAgree s)
    (distinct : s.emittedRows.Pairwise fun a b => a.id ≠ b.id) (bound : ∀ r ∈ s.emittedRows, r.id < s.emittedIds)
    {id : Nat} {a : Arrivals} {source : ArrivalSource} (found : s.arrivalsOf id = some a) (fits : s.fits a source = true) :
    ArrivalsAgree (s.setArrivals id fun b => { b with sources := b.sources ++ [source], waiting := false }) := by
  obtain ⟨held, isId⟩ := arrivalsOf_mem found
  let t := s.setArrivals id fun b => { b with sources := b.sources ++ [source], waiting := false }
  have madeIs : t.arrivalsMade = s.arrivalsMade.map fun b => if b.id == id then { b with sources := b.sources ++ [source], waiting := false } else b := rfl
  have ha := h.each a held
  /- The `Arrivals` with the new source agrees. -/
  have joinedAgree : ArrivalAgree t { a with sources := a.sources ++ [source], waiting := false } := by
    have readsOfGrows : ∀ key, s.readsOf a key = true → t.readsOf { a with sources := a.sources ++ [source], waiting := false } key = true := by
      intro key has
      obtain ⟨r, mem, its⟩ := List.any_eq_true.mp has
      refine List.any_eq_true.mpr ⟨r, mem, ?_⟩
      simp only [Bool.and_eq_true] at its ⊢
      exact ⟨(reads_joined a source r).mpr (Or.inl its.1), its.2⟩
    /- An `EmittedRows` that the `Arrivals` reads with the new source is one it read, or the new one. -/
    have readsCases : ∀ r ∈ s.emittedRows, ({ a with sources := a.sources ++ [source], waiting := false } : Arrivals).reads r = true →
        a.reads r = true ∨ (source = .rows r.id ∧ r.call = a.call ∧ s.inArrivals r.id = false ∧ r.waiting = false
          ∧ s.readsOf a r.key = false) := by
      intro r mem reads
      rcases (reads_joined a source r).mp reads with old | new
      · exact Or.inl old
      · right
        subst new
        obtain ⟨rows, rowsFound, call, unread, calm, other⟩ := fits_rows fits
        obtain ⟨rowsHeld, rowsId⟩ := find_rows rowsFound
        have same := same_of_pairwise distinct rowsHeld mem rowsId
        subst same
        exact ⟨rfl, call, rowsId ▸ unread, calm, other⟩
    refine ⟨ha.inRecord, ha.following, ha.given, fun item mem none => List.mem_append_left _ (ha.results item mem none),
      fun item mem some => readsOfGrows _ (ha.rows item mem some), ha.once, fun r mem reads => ?_,
      fun r mem r' mem' reads reads' key => ?_, fun i mem => ?_, fun i mem => ?_, ha.number⟩
    · rcases readsCases r mem reads with old | ⟨_, call, _, calm, other⟩
      · exact ha.read r mem old
      · refine ⟨call, calm, ?_⟩
        rw [rowNumbers_unread ha other]
        exact List.nil_suffix
    · rcases readsCases r mem reads with old | ⟨newR, _, _, _, otherR⟩
      · rcases readsCases r' mem' reads' with old' | ⟨_, _, _, _, otherR'⟩
        · exact ha.single r mem r' mem' old old' key
        · have has : s.readsOf a r'.key = true := List.any_eq_true.mpr ⟨r, mem, by simp [old, key]⟩
          rw [otherR'] at has; cases has
      · rcases readsCases r' mem' reads' with old' | ⟨newR', _, _, _, _⟩
        · have has : s.readsOf a r.key = true := List.any_eq_true.mpr ⟨r', mem', by simp [old', key]⟩
          rw [otherR] at has; cases has
        · rw [newR] at newR'
          exact (ArrivalSource.rows.inj newR')
    · rcases List.mem_append.mp mem with old | new
      · exact ha.sourced i old
      · simp only [List.mem_singleton] at new
        subst new
        obtain ⟨rows, rowsFound, _⟩ := fits_rows fits
        obtain ⟨rowsHeld, rowsId⟩ := find_rows rowsFound
        exact ⟨rows, rowsHeld, rowsId⟩
    · rcases List.mem_append.mp mem with old | new
      · exact ha.rowIds i old
      · simp only [List.mem_singleton] at new
        subst new
        obtain ⟨rows, rowsFound, _⟩ := fits_rows fits
        obtain ⟨rowsHeld, rowsId⟩ := find_rows rowsFound
        rw [← rowsId]
        exact bound rows rowsHeld
  /- Every `Arrivals` but that one is as it was. -/
  have cases_ : ∀ b ∈ t.arrivalsMade, (b = { a with sources := a.sources ++ [source], waiting := false }) ∨ (b ∈ s.arrivalsMade ∧ b.id ≠ id) := by
    intro b mem
    rw [madeIs] at mem
    obtain ⟨b₀, held₀, rfl⟩ := List.mem_map.mp mem
    by_cases its : (b₀.id == id) = true
    · rw [ite_eq_left its]
      have same := h.same_id held₀ held (by rw [beq_iff_eq.mp its, isId])
      subst same
      exact Or.inl rfl
    · rw [ite_eq_right its]
      exact Or.inr ⟨held₀, by simpa using its⟩
  have joinedMem : ({ a with sources := a.sources ++ [source], waiting := false } : Arrivals) ∈ t.arrivalsMade := by
    rw [madeIs]
    exact List.mem_map.mpr ⟨a, held, by rw [ite_eq_left (by simp [isId])]⟩
  have keepsFields : ∀ (made : List Arrivals), made.map (fun b => (b.id, b.call, b.number, b.taken, b.oracle))
      = (made.map fun b => if b.id == id then { b with sources := b.sources ++ [source], waiting := false } else b).map
        (fun b => (b.id, b.call, b.number, b.taken, b.oracle)) := by
    intro made
    rw [List.map_map]
    refine List.map_congr_left fun b _ => ?_
    simp only [Function.comp]
    split <;> rfl
  refine ⟨fun b mem => ?_, ?_, fun b mem c mem' i rb rc => ?_, ?_, fun row mem => ?_, fun b mem => ?_⟩
  · rcases cases_ b mem with rfl | ⟨old, _⟩
    · exact joinedAgree
    · exact { h.each b old with }
  · show (s.arrivalsMade.map fun b => if b.id == id then { b with sources := b.sources ++ [source], waiting := false } else b).map (·.id)
      = List.range s.arrivalsIds
    rw [List.map_map, ← h.ids]
    refine List.map_congr_left fun b _ => ?_
    simp only [Function.comp]
    split <;> rfl
  · rcases cases_ b mem with rfl | ⟨oldB, idB⟩
    · rcases cases_ c mem' with rfl | ⟨oldC, idC⟩
      · rfl
      · rcases List.mem_append.mp rb with fromA | fromNew
        · exact h.readOnce a held c oldC i fromA rc
        · simp only [List.mem_singleton] at fromNew
          subst fromNew
          obtain ⟨_, _, _, unread, _, _⟩ := fits_rows fits
          have read : s.inArrivals i = true := List.any_eq_true.mpr ⟨c, oldC, by simpa [List.contains_iff_mem] using rc⟩
          rw [unread] at read; cases read
    · rcases cases_ c mem' with rfl | ⟨oldC, _⟩
      · rcases List.mem_append.mp rc with fromA | fromNew
        · exact h.readOnce b oldB a held i rb fromA
        · simp only [List.mem_singleton] at fromNew
          subst fromNew
          obtain ⟨_, _, _, unread, _, _⟩ := fits_rows fits
          have read : s.inArrivals i = true := List.any_eq_true.mpr ⟨b, oldB, by simpa [List.contains_iff_mem] using rb⟩
          rw [unread] at read; cases read
      · exact h.readOnce b oldB c oldC i rb rc
  · rw [madeIs, List.pairwise_map]
    refine h.distinct.imp fun {b c} differ => ?_
    by_cases ib : (b.id == id) = true <;> by_cases ic : (c.id == id) = true
      <;> simp only [ib, ic, ↓reduceIte] <;> exact differ
  · obtain ⟨b, held', call, number⟩ := h.rowsOf row mem
    by_cases ib : (b.id == id) = true
    · exact ⟨{ b with sources := b.sources ++ [source], waiting := false },
        by rw [madeIs]; exact List.mem_map.mpr ⟨b, held', by rw [ite_eq_left ib]⟩, call, number⟩
    · exact ⟨b, by rw [madeIs]; exact List.mem_map.mpr ⟨b, held', by rw [ite_eq_right ib]⟩, call, number⟩
  · rcases cases_ b mem with rfl | ⟨old, _⟩
    · exact h.record a held
    · exact h.record b old

theorem ArrivalsAgree.addSource {s : FlowDriverState} (h : ArrivalsAgree s)
    (distinct : s.emittedRows.Pairwise fun a b => a.id ≠ b.id) (bound : ∀ r ∈ s.emittedRows, r.id < s.emittedIds)
    (id : Nat) (source : ArrivalSource) : ArrivalsAgree (s.addSource id source) := by
  rcases addSource_cases s id source with eq | ⟨a, key, found, _, _, fits, ⟨_, eq⟩ | ⟨_, eq⟩⟩ <;> rw [eq]
  · exact h
  · exact ((h.joined distinct bound found fits).keeps (ownWaited_quiet _ _ key).toKeeps).keeps
      (enqueue_quiet _ key).toKeeps
  · exact h.joined distinct bound found fits


theorem ownWaited_rows (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) :
    (s.ownWaited call key).emittedRows = s.emittedRows ∧ (s.ownWaited call key).emittedIds = s.emittedIds := by
  unfold FlowDriverState.ownWaited
  cases call with
  | none => exact ⟨rfl, rfl⟩
  | some path => dsimp only; split <;> exact ⟨rfl, rfl⟩

theorem addSource_rows (s : FlowDriverState) (id : Nat) (source : ArrivalSource) :
    (s.addSource id source).emittedRows = s.emittedRows ∧ (s.addSource id source).emittedIds = s.emittedIds := by
  rcases addSource_cases s id source with eq | ⟨a, key, _, _, _, _, ⟨_, eq⟩ | ⟨_, eq⟩⟩ <;> rw [eq]
  · exact ⟨rfl, rfl⟩
  · rw [enqueue_rows, (ownWaited_rows _ _ _).1, (enqueue_frame _ key).emittedIds, (ownWaited_rows _ _ _).2]
    exact ⟨rfl, rfl⟩
  · exact ⟨rfl, rfl⟩

theorem ArrivalsAgree.addEach {s : FlowDriverState} (h : ArrivalsAgree s)
    (distinct : s.emittedRows.Pairwise fun a b => a.id ≠ b.id) (bound : ∀ r ∈ s.emittedRows, r.id < s.emittedIds)
    (id : Nat) (sources : List ArrivalSource) : ArrivalsAgree (sources.foldl (fun t source => t.addSource id source) s) := by
  induction sources generalizing s with
  | nil => exact h
  | cons source rest ih =>
    obtain ⟨rows, ids⟩ := addSource_rows s id source
    exact ih (h.addSource distinct bound id source) (by rw [rows]; exact distinct) (by rw [rows, ids]; exact bound)

theorem ArrivalsAgree.arrivals {s : FlowDriverState} (h : ArrivalsAgree s)
    (distinct : s.emittedRows.Pairwise fun a b => a.id ≠ b.id) (bound : ∀ r ∈ s.emittedRows, r.id < s.emittedIds)
    (call : FlowCallPath) (oracle : List ArrivalItem) (marks : List (Option ArrivalMark)) (sources : List ArrivalSource) :
    ArrivalsAgree (s.arrivals call oracle marks sources).1 := by
  rcases arrivals_cases s call oracle marks sources with ⟨eq, _⟩ | ⟨found, is, eq⟩ <;> rw [eq]
  · exact h
  · exact (h.openArrivals is oracle marks).addEach distinct bound _ _

/-! ## A read of an `Arrivals` -/

/-- What `liveNext` does: gives the first item given that is the next of a source; or, with none,
ends the `Arrivals` once every source ended, and waits before that. -/
theorem liveNext_cases (s : FlowDriverState) (env : ArrivalsEnv) (a : Arrivals) (follows : Bool) :
    (∃ item, s.gave.find? (s.offers a) = some item ∧ s.liveNext env a follows = (s.takeItem env a item false, .item item))
      ∨ (s.gave.find? (s.offers a) = none ∧ a.sources.all (s.sourceOver a) = true
          ∧ s.liveNext env a follows = (s.endArrivals a follows, .ended))
      ∨ (s.gave.find? (s.offers a) = none ∧ a.sources.all (s.sourceOver a) = false
          ∧ s.liveNext env a follows = (s.setArrivals a.id fun b => { b with follows := follows, waiting := true }, .waits)) := by
  unfold FlowDriverState.liveNext
  split
  · rename_i item found
    exact Or.inl ⟨item, found, rfl⟩
  · rename_i none
    by_cases over : a.sources.all (s.sourceOver a) = true
    · exact Or.inr (Or.inl ⟨none, over, by rw [ite_eq_left over]⟩)
    · exact Or.inr (Or.inr ⟨none, by simpa using over, by rw [ite_eq_right over]⟩)

/-- What `nextArrival` does: nothing; or, of an open `Arrivals` that its flow call reads, it gives
the record's item at its place, available from the record; goes on in the order its items arrived,
no longer following the record but past its end; or waits for the record's item. -/
theorem nextArrival_cases (s : FlowDriverState) (env : ArrivalsEnv) (call : FlowCallPath) (id : Nat) :
    ((s.nextArrival env call id).1 = s
        ∧ ((s.nextArrival env call id).2 = .ended ∨ (s.nextArrival env call id).2 = .refused))
      ∨ ∃ a, s.arrivalsOf id = some a ∧ a.call = call ∧ a.state = .«open»
        ∧ ((∃ item, a.follows = true ∧ a.oracle[a.taken.length]? = some item ∧ s.offers a item = true
              ∧ s.fromRecord env item a.markAt = true ∧ s.nextArrival env call id = (s.takeItem env a item true, .item item))
          ∨ (∃ follows, (follows = true → a.follows = true ∧ a.oracle[a.taken.length]? = none)
              ∧ (follows = false → a.follows = false ∨ ∃ item, a.oracle[a.taken.length]? = some item
                  ∧ (s.offers a item = false ∨ s.lost env item a.markAt = true) ∧ ¬(s.offers a item = true ∧ s.fromRecord env item a.markAt = true))
              ∧ s.nextArrival env call id = s.liveNext env a follows)
          ∨ (a.follows = true ∧ ∃ item, a.oracle[a.taken.length]? = some item ∧ s.offers a item = true
              ∧ s.fromRecord env item a.markAt = false ∧ s.lost env item a.markAt = false
              ∧ s.nextArrival env call id = (s.setArrivals id fun b => { b with waiting := true }, .waits))) := by
  unfold FlowDriverState.nextArrival
  split
  · exact Or.inl ⟨rfl, Or.inl rfl⟩
  · rename_i a found
    by_cases other : (a.call != call) = true
    · exact Or.inl (by rw [ite_eq_left other]; exact ⟨rfl, Or.inr rfl⟩)
    · rw [ite_eq_right other]
      have callIs : a.call = call := by simpa using other
      by_cases shut : (a.state != .«open») = true
      · exact Or.inl (by rw [ite_eq_left shut]; exact ⟨rfl, Or.inl rfl⟩)
      · rw [ite_eq_right shut]
        have opened : a.state = .«open» := by simpa using shut
        refine Or.inr ⟨a, found, callIs, opened, ?_⟩
        by_cases unfollowed : (!a.follows) = true
        · rw [ite_eq_left unfollowed]
          exact Or.inr (Or.inl ⟨false, nofun, fun _ => Or.inl (by simpa using unfollowed), rfl⟩)
        · rw [ite_eq_right unfollowed]
          have follows : a.follows = true := by simpa using unfollowed
          split
          · rename_i past
            exact Or.inr (Or.inl ⟨true, fun _ => ⟨follows, past⟩, nofun, rfl⟩)
          · rename_i item at_
            by_cases available : (s.offers a item && s.fromRecord env item a.markAt) = true
            · rw [ite_eq_left available]
              simp only [Bool.and_eq_true] at available
              exact Or.inl ⟨item, follows, at_, available.1, available.2, rfl⟩
            · rw [ite_eq_right available]
              by_cases leaves : (!s.offers a item || s.lost env item a.markAt) = true
              · rw [ite_eq_left leaves]
                refine Or.inr (Or.inl ⟨false, nofun, fun _ => Or.inr ⟨item, at_, ?_, ?_⟩, rfl⟩)
                · simpa using leaves
                · simpa using available
              · rw [ite_eq_right leaves]
                simp only [Bool.or_eq_true, Bool.not_eq_true', not_or, Bool.not_eq_false] at leaves
                have unrecorded : s.fromRecord env item a.markAt = false := by simpa [leaves.1] using available
                exact Or.inr (Or.inr ⟨follows, item, at_, leaves.1, unrecorded, by simpa using leaves.2, rfl⟩)

/-- Two `Arrivals` of one flow call and one number are one. -/
theorem ArrivalsAgree.same_named {s : FlowDriverState} (h : ArrivalsAgree s) {a b : Arrivals} (ma : a ∈ s.arrivalsMade)
    (mb : b ∈ s.arrivalsMade) (call : a.call = b.call) (number : a.number = b.number) : a = b := by
  have distinct : s.arrivalsMade.Pairwise fun a b => (a.call, a.number) ≠ (b.call, b.number) :=
    h.distinct.imp fun differ same => by
      simp only [Prod.mk.injEq] at same
      rcases differ with differ | differ
      · exact differ same.1
      · exact differ same.2
  exact same_of_pairwise (f := fun a => (a.call, a.number)) distinct ma mb (by rw [call, number])

/-- A row of `a` names no other `Arrivals`. -/
theorem ArrivalsAgree.row_other {s : FlowDriverState} (h : ArrivalsAgree s) {a b : Arrivals} (ma : a ∈ s.arrivalsMade)
    (mb : b ∈ s.arrivalsMade) (differ : b.id ≠ a.id) :
    ¬(a.call.id = b.call.id ∧ a.number = b.number) := by
  rintro ⟨call, number⟩
  exact differ (by rw [h.same_named mb ma (FlowCallPath.id_inj call.symm) number.symm])

theorem prefix_snoc {l m : List ArrivalItem} {x : ArrivalItem} (h : l <+: m) (at_ : m[l.length]? = some x) : l ++ [x] <+: m := by
  obtain ⟨rest, rfl⟩ := h
  cases rest with
  | nil => simp at at_
  | cons y ys =>
    simp only [List.getElem?_append_right (Nat.le_refl _), Nat.sub_self, List.getElem?_cons_zero,
      Option.some.injEq] at at_
    subst at_
    exact ⟨ys, by simp⟩

theorem suffix_snoc {l : List Nat} {n : Nat} (h : l <:+ List.range n) : l ++ [n] <:+ List.range (n + 1) := by
  obtain ⟨front, eq⟩ := h
  exact ⟨front, by rw [List.range_succ, ← eq, List.append_assoc]⟩

theorem rowNumbers_snoc (key : Key) (items : List ArrivalItem) (item : ArrivalItem) :
    rowNumbers key (items ++ [item]) = rowNumbers key items ++ (if item.key == key then item.row.toList else []) := by
  unfold rowNumbers
  rw [List.filterMap_append]
  congr 1
  simp only [List.filterMap_cons, List.filterMap_nil]
  by_cases its : (item.key == key) = true
  · rw [ite_eq_left its, ite_eq_left its]
    cases item.row <;> rfl
  · rw [ite_eq_right its, ite_eq_right its]

theorem mem_rowNumbers {items : List ArrivalItem} {item : ArrivalItem} {n : Nat} (mem : item ∈ items)
    (row : item.row = some n) : n ∈ rowNumbers item.key items := by
  unfold rowNumbers
  exact List.mem_filterMap.mpr ⟨item, mem, by simp [row]⟩

/-- What `EmittedRows.next` takes: the next row, of one that is open and has a row given that it did
not get. -/
theorem next_takes (r : EmittedRows) (count : Nat) (over : Bool) (opened : r.state = .«open») (fresh : r.taken < count) :
    (r.next count over).1 = { r with taken := r.taken + 1, numbers := r.numbers ++ [r.taken], waiting := false } := by
  unfold EmittedRows.next
  simp [opened, fresh]

/-- What `EmittedRows.next` ends: it gives no row, and leaves one on which no read waits waiting for
none. -/
theorem next_ended (r : EmittedRows) (count : Nat) (over : Bool) (ended : (r.next count over).2 = .ended)
    (calm : r.waiting = false) :
    (r.next count over).1.taken = r.taken ∧ (r.next count over).1.waiting = false := by
  unfold EmittedRows.next at ended ⊢
  split
  · exact ⟨rfl, calm⟩
  · rename_i opened
    rw [ite_eq_right opened] at ended
    split
    · rename_i fresh
      rw [ite_eq_left fresh] at ended
      cases ended
    · split
      · exact ⟨rfl, rfl⟩
      · rename_i fresh over
        rw [ite_eq_right fresh, ite_eq_right over] at ended
        cases ended


/-- An `Arrivals` that changes in whether it follows its record and whether it waits, so that it
follows its record only if it did, keeps them agreeing. -/
theorem ArrivalsAgree.refollow {s : FlowDriverState} (h : ArrivalsAgree s) {a : Arrivals} (held : a ∈ s.arrivalsMade)
    (follows waiting : Bool) (only : follows = true → a.follows = true) :
    ArrivalsAgree (s.setArrivals a.id fun b => { b with follows := follows, waiting := waiting }) := by
  let change : Arrivals → Arrivals := fun b => if b.id == a.id then { b with follows := follows, waiting := waiting } else b
  have madeIs : (s.setArrivals a.id fun b => { b with follows := follows, waiting := waiting }).arrivalsMade
      = s.arrivalsMade.map change := rfl
  have cases_ : ∀ b ∈ (s.setArrivals a.id fun b => { b with follows := follows, waiting := waiting }).arrivalsMade,
      b = { a with follows := follows, waiting := waiting } ∨ b ∈ s.arrivalsMade := by
    intro b mem
    rw [madeIs] at mem
    obtain ⟨b₀, held₀, rfl⟩ := List.mem_map.mp mem
    by_cases its : (b₀.id == a.id) = true
    · have same := h.same_id held₀ held (beq_iff_eq.mp its)
      subst same
      exact Or.inl (by simp [change])
    · exact Or.inr (by simp only [change, its, Bool.false_eq_true, ↓reduceIte]; exact held₀)
  have fields : ∀ b, (change b).id = b.id ∧ (change b).call = b.call ∧ (change b).number = b.number
      ∧ (change b).sources = b.sources ∧ (change b).taken = b.taken ∧ (change b).oracle = b.oracle := by
    intro b; simp only [change]; split <;> exact ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
  have ha := h.each a held
  refine ⟨fun b mem => ?_, ?_, fun b mem c mem' i rb rc => ?_, ?_, fun row mem => ?_, fun b mem => ?_⟩
  · rcases cases_ b mem with rfl | old
    · exact { ha with following := fun follows' => ha.following (only follows') }
    · exact { h.each b old with }
  · show (s.arrivalsMade.map change).map (·.id) = List.range s.arrivalsIds
    rw [List.map_map, ← h.ids]
    exact List.map_congr_left fun b _ => (fields b).1
  · rw [madeIs] at mem mem'
    obtain ⟨b₀, held₀, rfl⟩ := List.mem_map.mp mem
    obtain ⟨c₀, held₀', rfl⟩ := List.mem_map.mp mem'
    rw [(fields b₀).1, (fields c₀).1]
    exact h.readOnce b₀ held₀ c₀ held₀' i ((fields b₀).2.2.2.1 ▸ rb) ((fields c₀).2.2.2.1 ▸ rc)
  · rw [madeIs, List.pairwise_map]
    exact h.distinct.imp fun {b c} differ => by rw [(fields b).2.1, (fields c).2.1, (fields b).2.2.1, (fields c).2.2.1]; exact differ
  · obtain ⟨b, held', call, number⟩ := h.rowsOf row mem
    exact ⟨change b, by rw [madeIs]; exact List.mem_map_of_mem held', by rw [call, (fields b).2.1],
      by rw [number, (fields b).2.2.1]⟩
  · rcases cases_ b mem with rfl | old
    · exact h.record a held
    · exact h.record b old

/-- `a` ends: each `EmittedRows` it reads ends as `EmittedRows.next` ends one, which takes no row,
for each of its sources ended. -/
theorem ArrivalsAgree.endArrivals {s : FlowDriverState} (h : ArrivalsAgree s) {a : Arrivals} (held : a ∈ s.arrivalsMade)
    (over : a.sources.all (s.sourceOver a) = true) (follows : Bool) (only : follows = true → a.follows = true) :
    ArrivalsAgree (s.endArrivals a follows) := by
  have ha := h.each a held
  /- Each `EmittedRows` that `a` reads ends, as it was in what `a` reads of it. -/
  have ends : ∀ r ∈ s.emittedRows, a.reads r = true →
      (r.next (s.rowsGiven r.key) (s.isDone r.key)).1.taken = r.taken
        ∧ (r.next (s.rowsGiven r.key) (s.isDone r.key)).1.waiting = false := by
    intro r mem reads
    have source : ArrivalSource.rows r.id ∈ a.sources := by simpa [Arrivals.reads] using reads
    have sourceOver := List.all_eq_true.mp over _ source
    simp only [FlowDriverState.sourceOver] at sourceOver
    have this := List.all_eq_true.mp sourceOver r mem
    simp only [bne_self_eq_false, Bool.false_or, beq_iff_eq] at this
    exact next_ended r _ _ this (ha.read r mem reads).2.1
  let change : Arrivals → Arrivals :=
    fun b => if b.id == a.id then { b with state := .ended, follows := follows, waiting := false } else b
  let f : EmittedRows → EmittedRows := fun rows => if a.reads rows then (rows.next (s.rowsGiven rows.key) (s.isDone rows.key)).1 else rows
  have madeIs : (s.endArrivals a follows).arrivalsMade = s.arrivalsMade.map change := rfl
  have rowsIs : (s.endArrivals a follows).emittedRows = s.emittedRows.map f := rfl
  have kept : ∀ r, (f r).id = r.id ∧ (f r).key = r.key ∧ (f r).call = r.call := by
    intro r; simp only [f]; split
    · exact next_kept _ _ _
    · exact ⟨rfl, rfl, rfl⟩
  have fields : ∀ b, (change b).id = b.id ∧ (change b).call = b.call ∧ (change b).number = b.number
      ∧ (change b).sources = b.sources ∧ (change b).taken = b.taken ∧ (change b).oracle = b.oracle := by
    intro b; simp only [change]; split <;> exact ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
  have cases_ : ∀ b ∈ (s.endArrivals a follows).arrivalsMade,
      b = { a with state := .ended, follows := follows, waiting := false } ∨ (b ∈ s.arrivalsMade ∧ b.id ≠ a.id) := by
    intro b mem
    rw [madeIs] at mem
    obtain ⟨b₀, held₀, rfl⟩ := List.mem_map.mp mem
    by_cases its : (b₀.id == a.id) = true
    · have same := h.same_id held₀ held (beq_iff_eq.mp its)
      subst same
      exact Or.inl (by simp [change])
    · have differ : b₀.id ≠ a.id := by simpa using its
      exact Or.inr ⟨by simp only [change, its, Bool.false_eq_true, ↓reduceIte]; exact held₀,
        by simp only [change, its, Bool.false_eq_true, ↓reduceIte]; exact differ⟩
  /- What an `Arrivals` reads after the end is what it read before, ended or as it was. -/
  have readsAfter : ∀ (b : Arrivals), b ∈ s.arrivalsMade → ∀ r ∈ (s.endArrivals a follows).emittedRows, b.reads r = true →
      ∃ old ∈ s.emittedRows, b.reads old = true ∧ old.id = r.id ∧ old.key = r.key ∧ old.call = r.call
        ∧ r.taken = old.taken ∧ r.waiting = false := by
    intro b mb r mem reads
    rw [rowsIs] at mem
    obtain ⟨old, oldHeld, rfl⟩ := List.mem_map.mp mem
    have readsOld : b.reads old = true := by simpa [Arrivals.reads, (kept old).1] using reads
    have calm := ((h.each b mb).read old oldHeld readsOld).2.1
    refine ⟨old, oldHeld, readsOld, (kept old).1.symm, (kept old).2.1.symm, (kept old).2.2.symm, ?_⟩
    simp only [f]
    split
    · rename_i readsA
      exact ends old oldHeld readsA
    · exact ⟨rfl, calm⟩
  have agreeAfter : ∀ (b c : Arrivals), b ∈ s.arrivalsMade → c.sources = b.sources → c.taken = b.taken
      → c.call = b.call → c.number = b.number → c.oracle = b.oracle → (c.follows = true → b.follows = true) →
      ArrivalAgree (s.endArrivals a follows) c := by
    intro b c mb sources taken call number oracle only'
    have hb := h.each b mb
    have readsOf : ∀ key, s.readsOf b key = true → (s.endArrivals a follows).readsOf c key = true := by
      intro key has
      obtain ⟨old, oldHeld, its⟩ := List.any_eq_true.mp has
      refine List.any_eq_true.mpr ⟨f old, by rw [rowsIs]; exact List.mem_map_of_mem oldHeld, ?_⟩
      simp only [Bool.and_eq_true, beq_iff_eq] at its ⊢
      exact ⟨by rw [reads_of sources]; simpa [Arrivals.reads, (kept old).1] using its.1, (kept old).2.1.trans its.2⟩
    have wrote : (s.endArrivals a follows).wrote c = s.wrote b := by
      simp [FlowDriverState.wrote, FlowDriverState.endArrivals, call, number]
    refine ⟨fun none => ?_, fun follows' => ?_, fun item mem => ?_, fun item mem none => ?_, fun item mem some => ?_, ?_,
      fun r mem reads => ?_, fun r mem r' mem' reads reads' key => ?_, fun i mem => ?_, fun i mem => ?_, ?_⟩
    · rw [taken, oracle]; exact hb.inRecord (wrote ▸ none)
    · rw [wrote]; exact hb.following (only' follows')
    · exact hb.given item (taken ▸ mem)
    · rw [sources]; exact hb.results item (taken ▸ mem) none
    · exact readsOf _ (hb.rows item (taken ▸ mem) some)
    · rw [taken]; exact hb.once
    · obtain ⟨old, oldHeld, readsOld, _, keyIs, callIs, takenIs, calm⟩ :=
        readsAfter b mb r mem (by rw [← reads_of sources]; exact reads)
      obtain ⟨callOld, _, inOrder⟩ := hb.read old oldHeld readsOld
      exact ⟨by rw [← callIs, callOld, call], calm, by rw [taken, takenIs, ← keyIs]; exact inOrder⟩
    · obtain ⟨old, oldHeld, readsOld, idIs, keyIs, _, _, _⟩ :=
        readsAfter b mb r mem (by rw [← reads_of sources]; exact reads)
      obtain ⟨old', oldHeld', readsOld', idIs', keyIs', _, _, _⟩ :=
        readsAfter b mb r' mem' (by rw [← reads_of sources]; exact reads')
      rw [← idIs, ← idIs']
      exact hb.single old oldHeld old' oldHeld' readsOld readsOld' (by rw [keyIs, keyIs', key])
    · obtain ⟨old, oldHeld, its⟩ := hb.sourced i (sources ▸ mem)
      exact ⟨f old, by rw [rowsIs]; exact List.mem_map_of_mem oldHeld, (kept old).1.trans its⟩
    · exact hb.rowIds i (sources ▸ mem)
    · rw [call, number]; exact hb.number
  refine ⟨fun b mem => ?_, ?_, fun b mem c mem' i rb rc => ?_, ?_, fun row mem => ?_, fun b mem => ?_⟩
  · rcases cases_ b mem with rfl | ⟨old, _⟩
    · exact agreeAfter a _ held rfl rfl rfl rfl rfl only
    · exact agreeAfter b b old rfl rfl rfl rfl rfl id
  · show (s.arrivalsMade.map change).map (·.id) = List.range s.arrivalsIds
    rw [List.map_map, ← h.ids]
    exact List.map_congr_left fun b _ => (fields b).1
  · rw [madeIs] at mem mem'
    obtain ⟨b₀, held₀, rfl⟩ := List.mem_map.mp mem
    obtain ⟨c₀, held₀', rfl⟩ := List.mem_map.mp mem'
    rw [(fields b₀).1, (fields c₀).1]
    exact h.readOnce b₀ held₀ c₀ held₀' i ((fields b₀).2.2.2.1 ▸ rb) ((fields c₀).2.2.2.1 ▸ rc)
  · rw [madeIs, List.pairwise_map]
    exact h.distinct.imp fun {b c} differ => by rw [(fields b).2.1, (fields c).2.1, (fields b).2.2.1, (fields c).2.2.1]; exact differ
  · obtain ⟨b, held', call, number⟩ := h.rowsOf row mem
    exact ⟨change b, by rw [madeIs]; exact List.mem_map_of_mem held', by rw [call, (fields b).2.1],
      by rw [number, (fields b).2.2.1]⟩
  · rcases cases_ b mem with rfl | ⟨old, _⟩
    · exact h.record a held
    · exact h.record b old


/-- A row of the shape the driver gives is counted. -/
theorem counted_of_row {item : ArrivalItem} {n : Nat} (row : item.row = some n) (formed : item.wellFormed = true) :
    item.counted = true := by
  obtain ⟨key, r, notice, q, d⟩ := item
  simp only at row
  subst row
  cases notice <;> cases q <;> cases d <;> simp_all [ArrivalItem.wellFormed, ArrivalItem.counted]

/-- What an item that is the next of a source of `a` is: a result, an outcome, a question or a
deadline of a source it did not give, of the shape the driver gives, or the next row of an open
`EmittedRows` it reads. -/
theorem offers_cases {s : FlowDriverState} {a : Arrivals} {item : ArrivalItem} (offers : s.offers a item = true) :
    (item.row = none ∧ item.source ∈ a.sources ∧ item ∉ a.taken ∧ item.wellFormed = true)
      ∨ ∃ n r, item.row = some n ∧ r ∈ s.emittedRows ∧ a.reads r = true ∧ r.key = item.key ∧ r.state = .«open»
          ∧ r.taken = n ∧ item.counted = true := by
  unfold FlowDriverState.offers at offers
  simp only [Bool.and_eq_true] at offers
  obtain ⟨formed, offers⟩ := offers
  cases row : item.row with
  | none =>
    rw [row] at offers
    simp only [Bool.and_eq_true, Bool.not_eq_true'] at offers
    refine Or.inl ⟨rfl, by simpa [List.contains_iff_mem] using offers.1, ?_, formed⟩
    simpa [List.contains_iff_mem] using offers.2
  | some n =>
    rw [row] at offers
    obtain ⟨r, mem, its⟩ := List.any_eq_true.mp offers
    simp only [Bool.and_eq_true, beq_iff_eq] at its
    exact Or.inr ⟨n, r, rfl, mem, its.1.1.1, its.1.1.2, its.1.2, its.2, counted_of_row row formed⟩

/-- An item of the shape the driver gives that is no row, given to the flow code, whose source is
over, was given by `a`. -/
theorem sourceOver_taken (s : FlowDriverState) (a : Arrivals) {item : ArrivalItem} (mem : item ∈ s.gave)
    (row : item.row = none) (formed : item.wellFormed = true) (over : s.sourceOver a item.source = true) :
    item ∈ a.taken := by
  obtain ⟨key, r, notice, q, d⟩ := item
  simp only at row
  subst row
  cases notice <;> cases q <;> cases d <;> simp only [ArrivalItem.wellFormed, Bool.false_eq_true] at formed
  · simpa [ArrivalItem.source, FlowDriverState.sourceOver, List.contains_iff_mem] using over
  · simp only [Option.isNone_none, Bool.true_and, beq_iff_eq] at formed
    subst formed
    simpa [ArrivalItem.source, FlowDriverState.sourceOver, List.contains_iff_mem, deadlineItem] using over
  · simp only [ArrivalItem.source, Option.isSome_some, ↓reduceIte, FlowDriverState.sourceOver, Bool.and_eq_true,
      List.all_eq_true] at over
    have := over.2 _ mem
    simpa [ArrivalItem.source, List.contains_iff_mem] using this
  · simpa [ArrivalItem.source, FlowDriverState.sourceOver, List.contains_iff_mem, outcomeItem] using over

/-- An item of the shape the driver gives that is no row and no question, whose source is over, was
given by `a`. -/
theorem sourceOver_taken' (s : FlowDriverState) (a : Arrivals) {item : ArrivalItem} (row : item.row = none)
    (formed : item.wellFormed = true) (ask : item.ask = none) (over : s.sourceOver a item.source = true) :
    item ∈ a.taken := by
  obtain ⟨key, r, notice, q, d⟩ := item
  simp only at row ask
  subst row ask
  cases notice <;> cases d <;> simp only [ArrivalItem.wellFormed, Bool.false_eq_true] at formed
  · simpa [ArrivalItem.source, FlowDriverState.sourceOver, List.contains_iff_mem] using over
  · simp only [Option.isNone_none, Bool.true_and, beq_iff_eq] at formed
    subst formed
    simpa [ArrivalItem.source, FlowDriverState.sourceOver, List.contains_iff_mem, deadlineItem] using over
  · simpa [ArrivalItem.source, FlowDriverState.sourceOver, List.contains_iff_mem, outcomeItem] using over

/-- A question of the shape the driver gives, whose source is over, is of a task whose result was
given. -/
theorem sourceOver_ask (s : FlowDriverState) (a : Arrivals) {item : ArrivalItem} {n : Nat}
    (formed : item.wellFormed = true) (ask : item.ask = some n) (over : s.sourceOver a item.source = true) :
    s.isDone item.key = true ∧ item.notice = none ∧ item.deadline = none := by
  obtain ⟨key, r, notice, q, d⟩ := item
  simp only at ask
  subst ask
  cases notice <;> cases d <;> simp only [ArrivalItem.wellFormed, Bool.false_eq_true] at formed
  simp only [ArrivalItem.source, Option.isSome_some, ↓reduceIte, FlowDriverState.sourceOver, Bool.and_eq_true] at over
  exact ⟨over.1, rfl, rfl⟩

/-- An item that is no row, of the questions of a task, is a question of the shape the driver gives. -/
theorem source_asks {x : ArrivalItem} {key : Key} (row : x.row = none) (is : x.source = .asks key) :
    x.counted = false ∧ x.wellFormed = true := by
  obtain ⟨k, r, nt, q, d⟩ := x
  simp only at row
  subst row
  cases nt <;> cases q <;> cases d <;> simp_all [ArrivalItem.source, ArrivalItem.counted, ArrivalItem.wellFormed]

/-- The source of a result: its task's result. -/
theorem source_result {item : ArrivalItem} (counted : item.counted = true) : item.source = .result item.key := by
  obtain ⟨notice, ask, deadline⟩ := counted_fields counted
  unfold ArrivalItem.source; rw [notice, deadline, ask]; rfl

/-- The source of an outcome: the outcome of its notice. -/
theorem source_outcome {item : ArrivalItem} {place : Nat} (is : item.notice = some place) :
    item.source = .outcome item.key place := by
  unfold ArrivalItem.source; rw [is]

/-- `a` gives the next item of one of its sources, given to the flow code: at its place in the
record, while it follows the record, or else in the order its items arrived, which the driver
records. This keeps them agreeing. -/
theorem ArrivalsAgree.takeItem {s : FlowDriverState} (h : ArrivalsAgree s)
    (distinct : s.emittedRows.Pairwise fun a b => a.id ≠ b.id) {a : Arrivals} (held : a ∈ s.arrivalsMade)
    {item : ArrivalItem} (offers : s.offers a item = true) (given : item ∈ s.gave) (givenItem : s.givenItem item = true)
    (env : ArrivalsEnv) (follows : Bool) (only : follows = true → a.follows = true ∧ a.oracle[a.taken.length]? = some item) :
    ArrivalsAgree (s.takeItem env a item follows) := by
  have ha := h.each a held
  let t := s.takeItem env a item follows
  let change : Arrivals → Arrivals := fun b =>
    if b.id == a.id then { b with taken := b.taken ++ [item], follows := follows, waiting := false } else b
  let f : EmittedRows → EmittedRows := fun rows =>
    if item.row.isSome && a.reads rows && rows.key == item.key then (rows.next (s.rowsGiven rows.key) (s.isDone rows.key)).1
    else rows
  let a' : Arrivals := { a with taken := a.taken ++ [item], follows := follows, waiting := false }
  let newRow : ArrivalRow :=
    { call := a.call.id, arrivals := a.number, place := a.taken.length, item := item, mark := env.markOf item }
  have madeIs : t.arrivalsMade = s.arrivalsMade.map change := rfl
  have rowsIs : t.emittedRows = s.emittedRows.map f := rfl
  have recordsIs : t.arrivalRows = if follows then s.arrivalRows else newRow :: s.arrivalRows := rfl
  have kept : ∀ r, (f r).id = r.id ∧ (f r).key = r.key ∧ (f r).call = r.call := by
    intro r; simp only [f]; split
    · exact next_kept _ _ _
    · exact ⟨rfl, rfl, rfl⟩
  have fields : ∀ b, (change b).id = b.id ∧ (change b).call = b.call ∧ (change b).number = b.number
      ∧ (change b).sources = b.sources := by
    intro b; simp only [change]; split <;> exact ⟨rfl, rfl, rfl, rfl⟩
  have cases_ : ∀ b ∈ t.arrivalsMade, b = a' ∨ (b ∈ s.arrivalsMade ∧ b.id ≠ a.id) := by
    intro b mem
    rw [madeIs] at mem
    obtain ⟨b₀, held₀, rfl⟩ := List.mem_map.mp mem
    by_cases its : (b₀.id == a.id) = true
    · have same := h.same_id held₀ held (beq_iff_eq.mp its)
      subst same
      exact Or.inl (by simp [change, a'])
    · have differ : b₀.id ≠ a.id := by simpa using its
      exact Or.inr ⟨by simp only [change, its, Bool.false_eq_true, ↓reduceIte]; exact held₀,
        by simp only [change, its, Bool.false_eq_true, ↓reduceIte]; exact differ⟩
  have a'Mem : a' ∈ t.arrivalsMade := by
    rw [madeIs]; exact List.mem_map.mpr ⟨a, held, by simp [change, a']⟩
  /- Which rows the driver records of each `Arrivals`. -/
  have wroteOther : ∀ b ∈ s.arrivalsMade, b.id ≠ a.id → t.wrote b = s.wrote b := by
    intro b mb differ
    have apart := h.row_other held mb differ
    simp only [FlowDriverState.wrote, recordsIs]
    split
    · rfl
    · rw [List.any_cons]
      have miss : (newRow.call == b.call.id && newRow.arrivals == b.number) = false := by
        simp only [newRow, Bool.and_eq_false_iff, beq_eq_false_iff_ne, ne_eq]
        by_cases call : a.call.id = b.call.id
        · exact Or.inr fun number => apart ⟨call, number⟩
        · exact Or.inl call
      rw [miss, Bool.false_or]
  have wroteA : t.wrote a' = (!follows || s.wrote a) := by
    simp only [FlowDriverState.wrote, recordsIs, a']
    split
    · rename_i yes; simp [yes]
    · rename_i no; simp [no, newRow]
  /- The one `EmittedRows` of the item's task that `a` reads takes the item's row. -/
  have advanced : ∀ r ∈ s.emittedRows, item.row.isSome = true → a.reads r = true → r.key = item.key →
      ∃ n, item.row = some n ∧ r.taken = n ∧ f r = { r with taken := r.taken + 1, numbers := r.numbers ++ [r.taken], waiting := false } := by
    intro r mem some reads key
    rcases offers_cases offers with ⟨none, _, _, _⟩ | ⟨n, r₀, row, mem₀, reads₀, key₀, opened, at_, notice⟩
    · rw [none] at some; cases some
    · have sameId := ha.single r₀ mem₀ r mem reads₀ reads (key₀.trans key.symm)
      have same := same_of_pairwise distinct mem₀ mem sameId
      subst same
      refine ⟨n, row, at_, ?_⟩
      have fresh : r₀.taken < s.rowsGiven r₀.key := by
        unfold FlowDriverState.givenItem at givenItem
        simp only [notice, row] at givenItem
        simpa [key₀, at_] using givenItem
      have takes := next_takes r₀ (s.rowsGiven r₀.key) (s.isDone r₀.key) opened fresh
      show (if (item.row.isSome && a.reads r₀ && r₀.key == item.key) = true then
        (r₀.next (s.rowsGiven r₀.key) (s.isDone r₀.key)).1 else r₀) = _
      rw [ite_eq_left (by simp [some, reads, key]), takes]
  /- What an `Arrivals` other than `a` reads is as it was. -/
  have readsOther : ∀ b ∈ s.arrivalsMade, b.id ≠ a.id → ∀ r ∈ s.emittedRows, b.reads r = true → f r = r := by
    intro b mb differ r mem reads
    simp only [f]
    split
    · rename_i cond
      simp only [Bool.and_eq_true] at cond
      have source : ArrivalSource.rows r.id ∈ a.sources := by simpa [Arrivals.reads] using cond.1.2
      have source' : ArrivalSource.rows r.id ∈ b.sources := by simpa [Arrivals.reads] using reads
      exact absurd (h.readOnce b mb a held r.id source' source) differ
    · rfl
  have readsOfAfter : ∀ (b : Arrivals) key, s.readsOf b key = true → t.readsOf b key = true := by
    intro b key has
    obtain ⟨old, oldHeld, its⟩ := List.any_eq_true.mp has
    refine List.any_eq_true.mpr ⟨f old, by rw [rowsIs]; exact List.mem_map_of_mem oldHeld, ?_⟩
    simp only [Bool.and_eq_true, beq_iff_eq] at its ⊢
    exact ⟨by simpa [Arrivals.reads, (kept old).1] using its.1, (kept old).2.1.trans its.2⟩
  have fromRows : ∀ r ∈ t.emittedRows, ∃ old ∈ s.emittedRows, f old = r := by
    intro r mem
    rw [rowsIs] at mem
    exact List.mem_map.mp mem
  /- The `Arrivals` that gave the item agrees. -/
  have agreeA : ArrivalAgree t a' := by
    refine ⟨fun none => ?_, fun follows' => ?_, fun x mem => ?_, fun x mem none => ?_, fun x mem some => ?_, ?_,
      fun r mem reads => ?_, fun r mem r' mem' reads reads' key => ?_, fun i mem => ?_, fun i mem => ?_, ha.number⟩
    · rw [wroteA] at none
      simp only [Bool.or_eq_false_iff, Bool.not_eq_false'] at none
      obtain ⟨followsTrue, unwritten⟩ := none
      exact prefix_snoc (ha.inRecord unwritten) (only followsTrue).2
    · rw [wroteA]
      simp only [a'] at follows'
      simp [follows', ha.following (only follows').1]
    · rcases List.mem_append.mp mem with old | new
      · exact ha.given x old
      · simp only [List.mem_singleton] at new; subst new; exact given
    · rcases List.mem_append.mp mem with old | new
      · exact ha.results x old none
      · simp only [List.mem_singleton] at new
        subst new
        rcases offers_cases offers with ⟨_, source, _, _⟩ | ⟨n, _, row, _⟩
        · exact source
        · rw [row] at none; cases none
    · rcases List.mem_append.mp mem with old | new
      · exact readsOfAfter a _ (ha.rows x old some)
      · simp only [List.mem_singleton] at new
        subst new
        rcases offers_cases offers with ⟨none, _, _, _⟩ | ⟨n, r, _, mem, reads, key, _⟩
        · rw [none] at some; cases some
        · exact readsOfAfter a _ (List.any_eq_true.mpr ⟨r, mem, by simp [reads, key]⟩)
    · refine List.nodup_append.mpr ⟨ha.once, by simp, fun x mem y new same => ?_⟩
      simp only [List.mem_singleton] at new
      subst new
      subst same
      rcases offers_cases offers with ⟨_, _, fresh, _⟩ | ⟨n, r, row, rMem, reads, key, _, at_, _⟩
      · exact fresh mem
      · have listed := mem_rowNumbers mem row
        have inOrder := (ha.read r rMem reads).2.2
        rw [← key] at listed
        have inRange := inOrder.subset listed
        rw [List.mem_range, ← at_] at inRange
        exact Nat.lt_irrefl _ inRange
    · obtain ⟨old, oldHeld, rfl⟩ := fromRows r mem
      have readsOld : a.reads old = true := by simpa [a', Arrivals.reads, (kept old).1] using reads
      obtain ⟨call, calm, inOrder⟩ := ha.read old oldHeld readsOld
      by_cases takes : item.row.isSome = true ∧ old.key = item.key
      · obtain ⟨n, row, at_, is⟩ := advanced old oldHeld takes.1 readsOld takes.2
        rw [is]
        refine ⟨call, rfl, ?_⟩
        show rowNumbers old.key (a.taken ++ [item]) <:+ List.range (old.taken + 1)
        rw [rowNumbers_snoc, ite_eq_left (by simp [takes.2]), row, at_]
        exact suffix_snoc (at_ ▸ inOrder)
      · have cond : (item.row.isSome && a.reads old && old.key == item.key) = false := by
          cases some : item.row.isSome
          · rfl
          · have differ : old.key ≠ item.key := fun same => takes ⟨some, same⟩
            simp [beq_eq_false_iff_ne.mpr differ]
        have same : f old = old := by
          show (if (item.row.isSome && a.reads old && old.key == item.key) = true then
            (old.next (s.rowsGiven old.key) (s.isDone old.key)).1 else old) = old
          rw [cond]
          rfl
        rw [same]
        refine ⟨call, calm, ?_⟩
        show rowNumbers old.key (a.taken ++ [item]) <:+ List.range old.taken
        rw [rowNumbers_snoc]
        by_cases its : (item.key == old.key) = true
        · rw [ite_eq_left its]
          cases row : item.row with
          | none => simpa using inOrder
          | some n => exact absurd ⟨by simp [row], (beq_iff_eq.mp its).symm⟩ takes
        · rw [ite_eq_right its, List.append_nil]; exact inOrder
    · obtain ⟨old, oldHeld, rfl⟩ := fromRows r mem
      obtain ⟨old', oldHeld', rfl⟩ := fromRows r' mem'
      rw [(kept old).1, (kept old').1]
      exact ha.single old oldHeld old' oldHeld' (by simpa [a', Arrivals.reads, (kept old).1] using reads)
        (by simpa [a', Arrivals.reads, (kept old').1] using reads') (by rw [← (kept old).2.1, ← (kept old').2.1]; exact key)
    · obtain ⟨old, oldHeld, its⟩ := ha.sourced i mem
      exact ⟨f old, by rw [rowsIs]; exact List.mem_map_of_mem oldHeld, (kept old).1.trans its⟩
    · exact ha.rowIds i mem
  /- Every other `Arrivals` agrees as it did. -/
  have agreeOther : ∀ b ∈ s.arrivalsMade, b.id ≠ a.id → ArrivalAgree t b := by
    intro b mb differ
    have hb := h.each b mb
    have back : ∀ r ∈ t.emittedRows, b.reads r = true → r ∈ s.emittedRows := by
      intro r mem reads
      obtain ⟨old, oldHeld, rfl⟩ := fromRows r mem
      have readsOld : b.reads old = true := by simpa [Arrivals.reads, (kept old).1] using reads
      rw [readsOther b mb differ old oldHeld readsOld]
      exact oldHeld
    refine ⟨fun none => hb.inRecord (by rw [← wroteOther b mb differ]; exact none),
      fun follows' => by rw [wroteOther b mb differ]; exact hb.following follows', hb.given, hb.results,
      fun x mem some => readsOfAfter b _ (hb.rows x mem some), hb.once, fun r mem reads => hb.read r (back r mem reads) reads,
      fun r mem r' mem' reads reads' key => hb.single r (back r mem reads) r' (back r' mem' reads') reads reads' key,
      fun i mem => ?_, hb.rowIds, hb.number⟩
    obtain ⟨old, oldHeld, its⟩ := hb.sourced i mem
    exact ⟨f old, by rw [rowsIs]; exact List.mem_map_of_mem oldHeld, (kept old).1.trans its⟩
  refine ⟨fun b mem => ?_, ?_, fun b mem c mem' i rb rc => ?_, ?_, fun row mem => ?_, fun b mem => ?_⟩
  · rcases cases_ b mem with rfl | ⟨old, differ⟩
    · exact agreeA
    · exact agreeOther b old differ
  · show (s.arrivalsMade.map change).map (·.id) = List.range s.arrivalsIds
    rw [List.map_map, ← h.ids]
    exact List.map_congr_left fun b _ => (fields b).1
  · rw [madeIs] at mem mem'
    obtain ⟨b₀, held₀, rfl⟩ := List.mem_map.mp mem
    obtain ⟨c₀, held₀', rfl⟩ := List.mem_map.mp mem'
    rw [(fields b₀).1, (fields c₀).1]
    exact h.readOnce b₀ held₀ c₀ held₀' i ((fields b₀).2.2.2 ▸ rb) ((fields c₀).2.2.2 ▸ rc)
  · rw [madeIs, List.pairwise_map]
    exact h.distinct.imp fun {b c} differ => by
      rw [(fields b).2.1, (fields c).2.1, (fields b).2.2.1, (fields c).2.2.1]; exact differ
  · rw [recordsIs] at mem
    split at mem
    · obtain ⟨b, held', call, number⟩ := h.rowsOf row mem
      exact ⟨change b, by rw [madeIs]; exact List.mem_map_of_mem held', by rw [call, (fields b).2.1],
        by rw [number, (fields b).2.2.1]⟩
    · rcases List.mem_cons.mp mem with rfl | old
      · exact ⟨a', a'Mem, rfl, rfl⟩
      · obtain ⟨b, held', call, number⟩ := h.rowsOf row old
        exact ⟨change b, by rw [madeIs]; exact List.mem_map_of_mem held', by rw [call, (fields b).2.1],
          by rw [number, (fields b).2.2.1]⟩
  · rcases cases_ b mem with rfl | ⟨old, differ⟩
    · rw [wroteA]
      show recordAfter a.oracle t.arrivalRows.reverse a.call.id a.number = _
      rw [recordsIs]
      split
      · rename_i yes
        obtain ⟨followsA, _⟩ := only yes
        have unwritten := ha.following followsA
        have recorded := h.record a held
        rw [unwritten, ite_eq_right Bool.false_ne_true] at recorded
        rw [recorded, yes, unwritten]
        rfl
      · rename_i no
        rw [List.reverse_cons]
        unfold recordAfter
        rw [List.foldl_append]
        have recorded := h.record a held
        unfold recordAfter at recorded
        rw [recorded]
        have fits : a.taken.length ≤ (if s.wrote a then a.taken else a.oracle).length := by
          cases written : s.wrote a
          · exact (ha.inRecord written).length_le
          · exact Nat.le_refl _
        simp only [List.foldl_cons, List.foldl_nil, ArrivalRow.apply, newRow, beq_self_eq_true, Bool.and_self,
          fits, decide_true, ↓reduceIte, no, Bool.not_false, Bool.true_or]
        cases written : s.wrote a
        · rw [ite_eq_right Bool.false_ne_true, ← List.prefix_iff_eq_take.mp (ha.inRecord written)]
        · rw [ite_eq_left rfl, List.take_length]
    · show recordAfter b.oracle t.arrivalRows.reverse b.call.id b.number = if t.wrote b then b.taken else b.oracle
      rw [wroteOther b old differ, recordsIs]
      split
      · exact h.record b old
      · rw [List.reverse_cons]
        unfold recordAfter
        rw [List.foldl_append]
        have recorded := h.record b old
        unfold recordAfter at recorded
        rw [recorded]
        simp only [List.foldl_cons, List.foldl_nil, ArrivalRow.apply]
        rw [ite_eq_right]
        simp only [Bool.and_eq_true, beq_iff_eq, newRow]
        exact fun both => h.row_other held old differ both.1


/-- The wait on the record's item changes only whether the `Arrivals` waits. -/
theorem setArrivals_waits {s : FlowDriverState} (h : ArrivalsAgree s) {id : Nat} {a : Arrivals}
    (found : s.arrivalsOf id = some a) :
    s.setArrivals id (fun b => { b with waiting := true })
      = s.setArrivals a.id (fun b => { b with follows := a.follows, waiting := true }) := by
  obtain ⟨held, isId⟩ := arrivalsOf_mem found
  subst isId
  unfold FlowDriverState.setArrivals
  congr 1
  refine List.map_congr_left fun b mem => ?_
  by_cases its : (b.id == a.id) = true
  · rw [ite_eq_left its, ite_eq_left its]
    have same := h.same_id mem held (beq_iff_eq.mp its)
    subst same
    rfl
  · rw [ite_eq_right its, ite_eq_right its]

/-- A read of an `Arrivals` keeps them agreeing. -/
theorem ArrivalsAgree.nextArrival {s : FlowDriverState} (h : ArrivalsAgree s) (gave : GaveAgree s)
    (distinct : s.emittedRows.Pairwise fun a b => a.id ≠ b.id) (env : ArrivalsEnv) (call : FlowCallPath) (id : Nat) :
    ArrivalsAgree (s.nextArrival env call id).1 := by
  rcases nextArrival_cases s env call id with ⟨eq, _⟩ | ⟨a, found, _, _, record | ⟨follows, onlyTrue, _, eq⟩ | waits⟩
  · rw [eq]; exact h
  · obtain ⟨held, _⟩ := arrivalsOf_mem found
    obtain ⟨item, follows, at_, offers, fromRecord, eq⟩ := record
    rw [eq]
    have givenItem : s.givenItem item = true := by
      unfold FlowDriverState.fromRecord at fromRecord
      simp only [Bool.and_eq_true] at fromRecord
      exact fromRecord.1.1
    exact h.takeItem distinct held offers ((gave item).mpr givenItem) givenItem env true fun _ => ⟨follows, at_⟩
  · obtain ⟨held, _⟩ := arrivalsOf_mem found
    rw [eq]
    rcases liveNext_cases s env a follows with ⟨item, find, eq'⟩ | ⟨_, over, eq'⟩ | ⟨_, _, eq'⟩ <;> rw [eq']
    · have given : item ∈ s.gave := List.mem_of_find?_eq_some find
      exact h.takeItem distinct held (List.find?_some find) given ((gave item).mp given) env false nofun
    · exact h.endArrivals held over follows fun yes => (onlyTrue yes).1
    · exact h.refollow held follows true fun yes => (onlyTrue yes).1
  · obtain ⟨held, _⟩ := arrivalsOf_mem found
    obtain ⟨_, _, _, _, _, _, eq⟩ := waits
    rw [eq, setArrivals_waits h found]
    exact h.refollow held a.follows true fun yes => yes

theorem GaveAgree.nextArrival {s : FlowDriverState} (h : GaveAgree s) (env : ArrivalsEnv) (call : FlowCallPath)
    (id : Nat) : GaveAgree (s.nextArrival env call id).1 := by
  obtain ⟨_, _, _, _, eq⟩ := nextArrival_advanced s env call id
  rw [eq]
  exact h.same rfl rfl rfl

theorem GaveAgree.addSource {s : FlowDriverState} (h : GaveAgree s) (id : Nat) (source : ArrivalSource) :
    GaveAgree (s.addSource id source) := by
  rcases addSource_cases s id source with eq | ⟨a, key, _, _, _, _, ⟨_, eq⟩ | ⟨_, eq⟩⟩ <;> rw [eq]
  · exact h
  · exact ((h.same (t := s.setArrivals id fun b => { b with sources := b.sources ++ [source], waiting := false }) rfl rfl rfl).quiet
      (ownWaited_quiet _ _ key)).quiet (enqueue_quiet _ key)
  · exact h.same rfl rfl rfl

theorem GaveAgree.addEach {s : FlowDriverState} (h : GaveAgree s) (id : Nat) (sources : List ArrivalSource) :
    GaveAgree (sources.foldl (fun t source => t.addSource id source) s) := by
  induction sources generalizing s with
  | nil => exact h
  | cons source rest ih => exact ih (h.addSource id source)

theorem GaveAgree.arrivals {s : FlowDriverState} (h : GaveAgree s) (call : FlowCallPath) (oracle : List ArrivalItem) (marks : List (Option ArrivalMark))
    (sources : List ArrivalSource) : GaveAgree (s.arrivals call oracle marks sources).1 := by
  rcases arrivals_cases s call oracle marks sources with ⟨eq, _⟩ | ⟨found, _, eq⟩ <;> rw [eq]
  · exact h
  · exact (h.same (t := s.openArrivals call oracle marks found.arrivals) rfl rfl rfl).addEach _ _

theorem create_quiet (s : FlowDriverState) (parent : Option FlowCallPath) : Quiet s (s.create parent).1 := by
  cases parent with
  | none =>
    exact Quiet.same rfl rfl rfl rfl (nextNumber_append _ rfl rfl) rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)
  | some up =>
    exact (setCall_quiet s up (fun call => { call with children := ((s.callOf up).map (·.children)).getD 0 + 1 })
      fun _ => ⟨rfl, rfl⟩).trans
      (Quiet.same rfl rfl rfl rfl (nextNumber_append _ rfl rfl) rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem))


/-! ## An `Arrivals` waits only for a task that may still give an item -/

/-- The task of each result and of the questions of each task an `Arrivals` has as a source was
given to the queue, or its result was given. -/
def ResultsQueued (s : FlowDriverState) : Prop :=
  ∀ a ∈ s.arrivalsMade, ∀ key, ArrivalSource.result key ∈ a.sources ∨ ArrivalSource.asks key ∈ a.sources →
    key ∈ s.queuedKeys ∨ s.isDone key = true

/-- What an `Arrivals` that waits waits on: a source whose task is open, given to the queue with no
result given; the outcome of a notice, one of its sources, that the driver did not give; or a
deadline, one of its sources, that the driver did not give. -/
def WaitsOn (s : FlowDriverState) (a : Arrivals) : Prop :=
  (∃ key ∈ s.«open», s.sourceOf a key = true)
    ∨ (∃ key place, ArrivalSource.outcome key place ∈ a.sources ∧ outcomeItem key place ∉ s.gave)
    ∨ ∃ call number, ArrivalSource.deadline call number ∈ a.sources ∧ deadlineItem call number ∉ s.gave

/-- Every `Arrivals` that waits is open and waits on something that may still give it an item
(`WaitsOn`). -/
def WaitsOpen (s : FlowDriverState) : Prop :=
  ∀ a ∈ s.arrivalsMade, a.waiting = true → a.state = .«open» ∧ s.WaitsOn a

theorem readsOf_kept {s t : FlowDriverState} (kept : ∀ old ∈ s.emittedRows, ∃ r ∈ t.emittedRows, r.id = old.id ∧ r.key = old.key)
    {a b : Arrivals} (sources : b.sources = a.sources) {key : Key} (has : s.readsOf a key = true) : t.readsOf b key = true := by
  obtain ⟨old, held, its⟩ := List.any_eq_true.mp has
  obtain ⟨r, rHeld, rId, rKey⟩ := kept old held
  refine List.any_eq_true.mpr ⟨r, rHeld, ?_⟩
  simp only [Bool.and_eq_true, beq_iff_eq] at its ⊢
  exact ⟨by rw [reads_of sources]; simpa [Arrivals.reads, rId] using its.1, rKey.trans its.2⟩

theorem sourceOf_kept {s t : FlowDriverState} (kept : ∀ old ∈ s.emittedRows, ∃ r ∈ t.emittedRows, r.id = old.id ∧ r.key = old.key)
    {a b : Arrivals} (sources : b.sources = a.sources) {key : Key} (has : s.sourceOf a key = true) : t.sourceOf b key = true := by
  unfold FlowDriverState.sourceOf at has ⊢
  simp only [Bool.or_eq_true] at has ⊢
  rcases has with (result | reads) | asks
  · exact Or.inl (Or.inl (by rw [sources]; exact result))
  · exact Or.inl (Or.inr (readsOf_kept kept sources reads))
  · exact Or.inr (by rw [sources]; exact asks)

theorem ResultsQueued.keeps {s t : FlowDriverState} (h : ResultsQueued s) (keeps : Keeps s t) : ResultsQueued t := by
  intro b mem key source
  obtain ⟨a, held, same⟩ := core_mem keeps.cores mem
  obtain ⟨_, _, _, sources, _⟩ := core_eq same
  rcases h a held key (sources ▸ source) with queued | done
  · exact Or.inl (keeps.queued key queued)
  · exact Or.inr (keeps.done key done)

/-- Whether an item is an outcome or a deadline: one a step of the run gives that is no wait for a
task. -/
def Untasked (item : ArrivalItem) : Prop :=
  item.notice.isSome = true ∨ item.deadline.isSome = true

/-- What an `Arrivals` waits on stays so in a record that keeps its sources, its `EmittedRows`, the
keys open, and every outcome and every deadline not given. -/
theorem WaitsOn.kept {s t : FlowDriverState} {a b : Arrivals}
    (kept : ∀ old ∈ s.emittedRows, ∃ r ∈ t.emittedRows, r.id = old.id ∧ r.key = old.key) (sources : b.sources = a.sources)
    (opened : ∀ key ∈ s.«open», key ∈ t.«open»)
    (ungiven : ∀ item, Untasked item → item ∉ s.gave → item ∉ t.gave) (h : s.WaitsOn a) :
    t.WaitsOn b := by
  rcases h with ⟨key, keyOpen, has⟩ | ⟨key, place, source, fresh⟩ | ⟨call, number, source, fresh⟩
  · exact .inl ⟨key, opened key keyOpen, sourceOf_kept kept sources has⟩
  · exact .inr (.inl ⟨key, place, sources ▸ source, ungiven _ (.inl rfl) fresh⟩)
  · exact .inr (.inr ⟨call, number, sources ▸ source, ungiven _ (.inr rfl) fresh⟩)

/-- Items that are no outcome and no deadline, once given, leave every outcome and every deadline not
given. -/
theorem ungiven_append {gave more : List ArrivalItem} (tasked : ∀ x ∈ more, x.notice = none ∧ x.deadline = none)
    (item : ArrivalItem) (untasked : Untasked item) (fresh : item ∉ gave) : item ∉ gave ++ more := by
  intro mem
  rcases List.mem_append.mp mem with old | new
  · exact fresh old
  · obtain ⟨notice, deadline⟩ := tasked item new
    rcases untasked with is | is
    · rw [notice] at is; cases is
    · rw [deadline] at is; cases is

theorem ungiven_snoc {gave : List ArrivalItem} {item : ArrivalItem} (notice : item.notice = none)
    (deadline : item.deadline = none) (other : ArrivalItem) (untasked : Untasked other) (fresh : other ∉ gave) :
    other ∉ gave ++ [item] :=
  ungiven_append (fun x mem => by simp only [List.mem_singleton] at mem; subst mem; exact ⟨notice, deadline⟩) other
    untasked fresh

theorem WaitsOpen.quiet {s t : FlowDriverState} (h : WaitsOpen s) (quiet : Quiet s t) : WaitsOpen t := by
  intro b mem waits
  obtain ⟨opened, on⟩ := h b (quiet.calm b mem waits) waits
  exact ⟨opened, on.kept quiet.rowsKept rfl quiet.opened (fun _ _ fresh => quiet.sameGave ▸ fresh)⟩

theorem wake_calm (s : FlowDriverState) (key : Key) {b : Arrivals} (mem : b ∈ s.wake key) (waits : b.waiting = true) :
    b ∈ s.arrivalsMade ∧ s.sourceOf b key = false := by
  unfold FlowDriverState.wake at mem
  obtain ⟨b₀, held, rfl⟩ := List.mem_map.mp mem
  by_cases its : (b₀.waiting && s.sourceOf b₀ key) = true
  · rw [ite_eq_left its] at waits; cases waits
  · rw [ite_eq_right its] at waits ⊢
    exact ⟨held, by simpa [waits] using its⟩

theorem WaitsOpen.giveRow {s : FlowDriverState} (h : WaitsOpen s) (key : Key) : WaitsOpen (s.giveRow key) := by
  intro b mem waits
  obtain ⟨held, _⟩ := wake_calm s key mem waits
  obtain ⟨opened, on⟩ := h b held waits
  exact ⟨opened, on.kept (giveRow_keeps s key).rowsKept rfl (fun _ mem => mem) (ungiven_snoc rfl rfl)⟩

theorem WaitsOpen.got {s : FlowDriverState} (h : WaitsOpen s) (result : FlowResult) : WaitsOpen (s.got result) := by
  have kept := (got_keeps s result).rowsKept
  unfold FlowDriverState.got at kept ⊢
  split
  · rename_i duplicate
    rw [ite_eq_left duplicate] at kept
    intro b mem waits
    obtain ⟨opened, on⟩ := h b mem waits
    exact ⟨opened, on.kept kept rfl (fun _ mem => mem) (fun _ _ fresh => fresh)⟩
  · rename_i duplicate
    rw [ite_eq_right duplicate] at kept
    intro b mem waits
    obtain ⟨held, unwoken⟩ := wake_calm s result.key mem waits
    obtain ⟨opened, on⟩ := h b held waits
    refine ⟨opened, ?_⟩
    rcases on with ⟨other, otherOpen, has⟩ | ⟨k, p, source, fresh⟩ | ⟨c, n, source, fresh⟩
    · have differ : other ≠ result.key := fun same => by rw [same, unwoken] at has; cases has
      exact .inl ⟨other, List.mem_filter.mpr ⟨otherOpen, by simpa using differ⟩, sourceOf_kept kept rfl has⟩
    · exact .inr (.inl ⟨k, p, source, ungiven_snoc (item := { key := result.key }) rfl rfl _ (.inl rfl) fresh⟩)
    · exact .inr (.inr ⟨c, n, source, ungiven_snoc (item := { key := result.key }) rfl rfl _ (.inr rfl) fresh⟩)

theorem WaitsOpen.give {s : FlowDriverState} (h : WaitsOpen s) : WaitsOpen s.give.1 := by
  rcases give_cases s with ⟨key, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨result, _, _, _, _, eq⟩ | ⟨result, _, _, _, eq⟩
    <;> rw [eq]
  · exact (h.quiet (Quiet.same (s := s) (t := { s with emittedKept := rest }) rfl rfl rfl rfl (fun _ => rfl) rfl rfl
      rfl rfl (fun _ mem => mem) (fun _ mem => mem))).giveRow key
  · exact h
  · exact h.giveRow result.key
  · exact (h.quiet (takeNext_quiet s)).got result

theorem ResultsQueued.addSource {s : FlowDriverState} (h : ResultsQueued s) (id : Nat) (source : ArrivalSource) :
    ResultsQueued (s.addSource id source) := by
  rcases addSource_cases s id source with eq | ⟨a, key, _, keyed, _, _, ⟨_, eq⟩ | ⟨task, eq⟩⟩ <;> rw [eq]
  · exact h
  rotate_left
  · intro b mem k src
    obtain ⟨src', isSrc, srcMem⟩ : ∃ src', (src' = .result k ∨ src' = .asks k) ∧ src' ∈ b.sources := by
      rcases src with h | h
      · exact ⟨_, .inl rfl, h⟩
      · exact ⟨_, .inr rfl, h⟩
    have back : ∀ c : Arrivals, src' ∈ c.sources → ArrivalSource.result k ∈ c.sources ∨ ArrivalSource.asks k ∈ c.sources :=
      fun c mem => by rcases isSrc with rfl | rfl <;> simp [mem]
    obtain ⟨b₀, held, rfl⟩ := List.mem_map.mp mem
    by_cases its : (b₀.id == id) = true
    · rw [ite_eq_left its] at srcMem
      rcases List.mem_append.mp srcMem with old | new
      · exact h b₀ held k (back b₀ old)
      · simp only [List.mem_singleton] at new
        subst new
        rcases isSrc with rfl | rfl <;> cases task
    · rw [ite_eq_right its] at srcMem
      exact h b₀ held k (back b₀ srcMem)
  · let u := s.setArrivals id fun b => { b with sources := b.sources ++ [source], waiting := false }
    have owned := ownWaited_quiet u (some a.call) key
    have queued := enqueue_tame (u.ownWaited (some a.call) key) key
    have madeIs : ((u.ownWaited (some a.call) key).enqueue key).arrivalsMade = u.arrivalsMade := by
      rcases enqueue_cases (u.ownWaited (some a.call) key) key with ⟨eq', _⟩ | ⟨_, _, _, eq'⟩ | ⟨_, _, _, eq'⟩ <;> rw [eq']
      all_goals
        unfold FlowDriverState.ownWaited
        dsimp only
        split <;> rfl
    intro b mem k src
    obtain ⟨src', isSrc, srcMem⟩ : ∃ src', (src' = .result k ∨ src' = .asks k) ∧ src' ∈ b.sources := by
      rcases src with h | h
      · exact ⟨_, .inl rfl, h⟩
      · exact ⟨_, .inr rfl, h⟩
    have back : ∀ c : Arrivals, src' ∈ c.sources → ArrivalSource.result k ∈ c.sources ∨ ArrivalSource.asks k ∈ c.sources :=
      fun c mem => by rcases isSrc with rfl | rfl <;> simp [mem]
    rw [madeIs] at mem
    obtain ⟨b₀, held, rfl⟩ := List.mem_map.mp mem
    have later : ∀ k, k ∈ s.queuedKeys ∨ s.isDone k = true →
        k ∈ ((u.ownWaited (some a.call) key).enqueue key).queuedKeys
          ∨ ((u.ownWaited (some a.call) key).enqueue key).isDone k = true := by
      intro k known
      rcases known with q | d
      · exact Or.inl (queued.1.queued k (owned.queued k q))
      · refine Or.inr ?_
        rw [queued.1.isDone]
        simp only [FlowDriverState.isDone] at d ⊢
        rw [owned.sameDone]
        exact d
    by_cases its : (b₀.id == id) = true
    · rw [ite_eq_left its] at srcMem
      rcases List.mem_append.mp srcMem with old | new
      · exact later k (h b₀ held k (back b₀ old))
      · simp only [List.mem_singleton] at new
        subst new
        rcases isSrc with rfl | rfl <;> simp only [FlowDriverState.sourceKey, Option.some.injEq] at keyed <;> subst keyed
          <;> exact queued.2
    · rw [ite_eq_right its] at srcMem
      exact later k (h b₀ held k (back b₀ srcMem))

theorem WaitsOpen.addSource {s : FlowDriverState} (h : WaitsOpen s) (id : Nat) (source : ArrivalSource) :
    WaitsOpen (s.addSource id source) := by
  have joined : WaitsOpen (s.setArrivals id fun b => { b with sources := b.sources ++ [source], waiting := false }) := by
    intro b mem waits
    obtain ⟨b₀, held, rfl⟩ := List.mem_map.mp mem
    by_cases its : (b₀.id == id) = true
    · rw [ite_eq_left its] at waits
      cases waits
    · rw [ite_eq_right its] at waits ⊢
      exact h b₀ held waits
  rcases addSource_cases s id source with eq | ⟨a, key, _, _, _, _, ⟨_, eq⟩ | ⟨_, eq⟩⟩ <;> rw [eq]
  · exact h
  · exact (joined.quiet (ownWaited_quiet _ _ key)).quiet (enqueue_quiet _ key)
  · exact joined

/-- The run's word that it knows outcomes wakes each `Arrivals` that waits with one of them as a
source, and leaves every other one waiting on what it waited on. -/
theorem WaitsOpen.decided {s : FlowDriverState} (h : WaitsOpen s) (handles : List Nat) (known : List (Key × Nat)) :
    WaitsOpen (s.decided handles known) := by
  intro b mem waits
  obtain ⟨b₀, held, rfl⟩ := List.mem_map.mp mem
  by_cases woken : (b₀.waiting && known.any fun o => b₀.sources.contains (.outcome o.1 o.2)) = true
  · rw [ite_eq_left woken] at waits; cases waits
  · rw [ite_eq_right woken] at waits ⊢
    obtain ⟨opened, on⟩ := h b₀ held waits
    refine ⟨opened, ?_⟩
    rcases on with ⟨key, keyOpen, has⟩ | ⟨key, place, source, fresh⟩ | ⟨c, n, source, fresh⟩
    · exact .inl ⟨key, keyOpen, has⟩
    · refine .inr (.inl ⟨key, place, source, fun given => ?_⟩)
      rcases List.mem_append.mp given with old | new
      · exact fresh old
      · obtain ⟨inMap, _⟩ := List.mem_filter.mp new
        obtain ⟨o, oMem, oIs⟩ := List.mem_map.mp inMap
        simp only [outcomeItem, ArrivalItem.mk.injEq, Option.some.injEq, true_and, and_true] at oIs
        apply woken
        simp only [waits, Bool.true_and, List.any_eq_true]
        exact ⟨o, oMem, by rw [oIs.1, oIs.2]; simpa [List.contains_iff_mem] using source⟩
    · refine .inr (.inr ⟨c, n, source, fun given => ?_⟩)
      rcases List.mem_append.mp given with old | new
      · exact fresh old
      · obtain ⟨inMap, _⟩ := List.mem_filter.mp new
        obtain ⟨o, _, oIs⟩ := List.mem_map.mp inMap
        simp [outcomeItem, deadlineItem] at oIs

/-- A raise of the questions given wakes each `Arrivals` that waits with a source of the task, and
leaves every other one waiting on what it waited on. -/
theorem WaitsOpen.raiseAsks {s : FlowDriverState} (h : WaitsOpen s) (key : Key) (count : Nat) :
    WaitsOpen (s.raiseAsks key count) := by
  by_cases fewer : count ≤ s.asksGivenOf key
  · have same : s.raiseAsks key count = { s with asksGiven := s.asksGiven, asksMade := s.asksMade } := by
      simp [FlowDriverState.raiseAsks, fewer]
    rw [same]
    exact h
  · intro b mem waits
    have madeIs : (s.raiseAsks key count).arrivalsMade = s.wake key := by
      simp only [FlowDriverState.raiseAsks, fewer, ↓reduceIte]
    have gaveIs : (s.raiseAsks key count).gave = s.gave ++ askItems key (s.asksGivenOf key) (count - s.asksGivenOf key) := by
      simp only [FlowDriverState.raiseAsks, fewer, ↓reduceIte]
    rw [madeIs] at mem
    obtain ⟨held, _⟩ := wake_calm s key mem waits
    obtain ⟨opened, on⟩ := h b held waits
    refine ⟨opened, WaitsOn.kept (s := s) (t := s.raiseAsks key count) (fun old mem => ⟨old, mem, rfl, rfl⟩) rfl
      (fun _ mem => mem) (fun item untasked fresh => ?_) on⟩
    rw [gaveIs]
    refine ungiven_append (fun x mem => ?_) item untasked fresh
    obtain ⟨n, _, rfl⟩ := List.mem_map.mp mem
    exact ⟨rfl, rfl⟩

theorem WaitsOpen.asked {s : FlowDriverState} (h : WaitsOpen s) (key : Key) : WaitsOpen (s.asked key).1 := by
  rw [asked_eq]
  split
  · exact h
  · exact h.raiseAsks key _

/-- A give of deadlines wakes each `Arrivals` that waits with one of them as a source, and leaves every
other one waiting on what it waited on. -/
theorem WaitsOpen.due {s : FlowDriverState} (h : WaitsOpen s) (ds : List Deadline) (reading : Option Time) :
    WaitsOpen (s.due ds reading) := by
  intro b mem waits
  obtain ⟨b₀, held, rfl⟩ := List.mem_map.mp mem
  by_cases woken : (b₀.waiting && ds.any fun d => b₀.sources.contains d.source) = true
  · rw [ite_eq_left woken] at waits; cases waits
  · rw [ite_eq_right woken] at waits ⊢
    obtain ⟨opened, on⟩ := h b₀ held waits
    refine ⟨opened, ?_⟩
    rcases on with ⟨key, keyOpen, has⟩ | ⟨key, place, source, fresh⟩ | ⟨c, n, source, fresh⟩
    · exact .inl ⟨key, keyOpen, has⟩
    · refine .inr (.inl ⟨key, place, source, fun given => ?_⟩)
      rcases List.mem_append.mp given with old | new
      · exact fresh old
      · obtain ⟨d, _, dIs⟩ := List.mem_map.mp new
        simp [Deadline.item, outcomeItem, deadlineItem] at dIs
    · refine .inr (.inr ⟨c, n, source, fun given => ?_⟩)
      rcases List.mem_append.mp given with old | new
      · exact fresh old
      · obtain ⟨d, dMem, dIs⟩ := List.mem_map.mp new
        simp only [Deadline.item, deadlineItem, ArrivalItem.mk.injEq, Option.some.injEq, Prod.mk.injEq, true_and]
          at dIs
        apply woken
        simp only [waits, Bool.true_and, List.any_eq_true]
        refine ⟨d, dMem, ?_⟩
        simp only [Deadline.source, dIs.1, dIs.2]
        simpa [List.contains_iff_mem] using source

theorem ResultsQueued.addEach {s : FlowDriverState} (h : ResultsQueued s) (id : Nat) (sources : List ArrivalSource) :
    ResultsQueued (sources.foldl (fun t source => t.addSource id source) s) := by
  induction sources generalizing s with
  | nil => exact h
  | cons source rest ih => exact ih (h.addSource id source)

theorem WaitsOpen.addEach {s : FlowDriverState} (h : WaitsOpen s) (id : Nat) (sources : List ArrivalSource) :
    WaitsOpen (sources.foldl (fun t source => t.addSource id source) s) := by
  induction sources generalizing s with
  | nil => exact h
  | cons source rest ih => exact ih (h.addSource id source)

theorem ResultsQueued.arrivals {s : FlowDriverState} (h : ResultsQueued s) (call : FlowCallPath)
    (oracle : List ArrivalItem) (marks : List (Option ArrivalMark)) (sources : List ArrivalSource) : ResultsQueued (s.arrivals call oracle marks sources).1 := by
  rcases arrivals_cases s call oracle marks sources with ⟨eq, _⟩ | ⟨found, _, eq⟩ <;> rw [eq]
  · exact h
  · refine ResultsQueued.addEach ?_ _ _
    intro b mem key src
    rcases List.mem_append.mp mem with old | new
    · exact h b old key src
    · simp only [List.mem_singleton] at new; subst new; rcases src with src | src <;> cases src

theorem WaitsOpen.arrivals {s : FlowDriverState} (h : WaitsOpen s) (call : FlowCallPath)
    (oracle : List ArrivalItem) (marks : List (Option ArrivalMark)) (sources : List ArrivalSource) : WaitsOpen (s.arrivals call oracle marks sources).1 := by
  rcases arrivals_cases s call oracle marks sources with ⟨eq, _⟩ | ⟨found, _, eq⟩ <;> rw [eq]
  · exact h
  · refine WaitsOpen.addEach ?_ _ _
    intro b mem waits
    rcases List.mem_append.mp mem with old | new
    · exact h b old waits
    · simp only [List.mem_singleton] at new; subst new; cases waits

/-- A call that changes no `Arrivals` in its sources, and keeps the keys queued and the results
given, keeps the tasks of the results they have as sources queued. -/
theorem ResultsQueued.mapped {s t : FlowDriverState} (h : ResultsQueued s) (g : Arrivals → Arrivals)
    (keeps : ∀ b, (g b).sources = b.sources) (madeIs : t.arrivalsMade = s.arrivalsMade.map g)
    (queued : t.queuedKeys = s.queuedKeys) (done : t.done = s.done) : ResultsQueued t := by
  intro b mem key src
  rw [madeIs] at mem
  obtain ⟨b₀, held, rfl⟩ := List.mem_map.mp mem
  rw [keeps] at src
  rw [queued]
  simp only [FlowDriverState.isDone, done]
  exact h b₀ held key src

/-- What a read of an `Arrivals` makes of the `Arrivals`: each changes in what it gave, whether it
follows its record, whether it is open, and whether it waits; and nothing else changes but the
`EmittedRows` it reads and the rows the driver records. -/
theorem nextArrival_made (s : FlowDriverState) (env : ArrivalsEnv) (call : FlowCallPath) (id : Nat) :
    ∃ g : Arrivals → Arrivals, (∀ b, (g b).sources = b.sources ∧ (g b).id = b.id ∧ (g b).call = b.call ∧ (g b).number = b.number ∧ (g b).oracle = b.oracle ∧ (g b).marks = b.marks)
      ∧ (s.nextArrival env call id).1.arrivalsMade = s.arrivalsMade.map g := by
  have setIs : ∀ (i : Nat) (change : Arrivals → Arrivals), (∀ b, (change b).sources = b.sources ∧ (change b).id = b.id ∧ (change b).call = b.call ∧ (change b).number = b.number ∧ (change b).oracle = b.oracle ∧ (change b).marks = b.marks) →
      ∃ g : Arrivals → Arrivals, (∀ b, (g b).sources = b.sources ∧ (g b).id = b.id ∧ (g b).call = b.call ∧ (g b).number = b.number ∧ (g b).oracle = b.oracle ∧ (g b).marks = b.marks)
        ∧ (s.setArrivals i change).arrivalsMade = s.arrivalsMade.map g := by
    intro i change keeps
    refine ⟨fun b => if b.id == i then change b else b, fun b => ?_, rfl⟩
    dsimp only
    split
    · exact keeps b
    · exact ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
  have liveIs : ∀ (a : Arrivals) (follows : Bool), ∃ g : Arrivals → Arrivals, (∀ b, (g b).sources = b.sources ∧ (g b).id = b.id ∧ (g b).call = b.call ∧ (g b).number = b.number ∧ (g b).oracle = b.oracle ∧ (g b).marks = b.marks)
      ∧ (s.liveNext env a follows).1.arrivalsMade = s.arrivalsMade.map g := by
    intro a follows
    rcases liveNext_cases s env a follows with ⟨item, _, eq⟩ | ⟨_, _, eq⟩ | ⟨_, _, eq⟩ <;> rw [eq]
    · refine ⟨fun b => if b.id == a.id then { b with taken := b.taken ++ [item], follows := false, waiting := false } else b,
        fun b => ?_, rfl⟩
      dsimp only
      split <;> exact ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
    · refine ⟨fun b => if b.id == a.id then { b with state := .ended, follows := follows, waiting := false } else b,
        fun b => ?_, rfl⟩
      dsimp only
      split <;> exact ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
    · exact setIs a.id _ fun _ => ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
  rcases nextArrival_cases s env call id with ⟨eq, _⟩ | ⟨a, _, _, _, ⟨item, _, _, _, _, eq⟩ | ⟨follows, _, _, eq⟩
      | ⟨_, _, _, _, _, _, eq⟩⟩
  · rw [eq]; exact ⟨fun b => b, fun _ => ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩, by rw [List.map_id']⟩
  · rw [eq]
    refine ⟨fun b => if b.id == a.id then { b with taken := b.taken ++ [item], follows := true, waiting := false } else b,
      fun b => ?_, rfl⟩
    dsimp only
    split <;> exact ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
  · rw [eq]; exact liveIs a follows
  · rw [eq]; exact setIs id _ fun _ => ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩

theorem ResultsQueued.nextArrival {s : FlowDriverState} (h : ResultsQueued s) (env : ArrivalsEnv)
    (call : FlowCallPath) (id : Nat) : ResultsQueued (s.nextArrival env call id).1 := by
  obtain ⟨g, keeps, madeIs⟩ := nextArrival_made s env call id
  obtain ⟨_, _, _, _, eq⟩ := nextArrival_advanced s env call id
  exact h.mapped g (fun b => (keeps b).1) madeIs (by rw [eq]) (by rw [eq])


/-- A key queued whose result was not given is open. -/
theorem open_of_queued {s : FlowDriverState} (keys : KeysOnce s) {key : Key} (known : key ∈ s.queuedKeys ∨ s.isDone key = true)
    (undone : s.isDone key = false) : key ∈ s.«open» := by
  rw [keys.opened, List.mem_filter]
  rcases known with queued | done
  · exact ⟨queued, by simp [undone]⟩
  · rw [undone] at done; cases done

/-- An `Arrivals` that waits for the next item of one of its sources, not available from the record
and not lost to it, waits for a task that is open, when the item is a result or a row: a row the run
carried that was not given, or any other of a task that did not start in the current invocation; and
for an outcome that was not given, when it is an outcome. -/
theorem record_waits_open {s : FlowDriverState} (keys : KeysOnce s) (emitted : EmittedAgree s) (results : ResultsQueued s)
    {a : Arrivals} (held : a ∈ s.arrivalsMade) {env : ArrivalsEnv} {item : ArrivalItem} (offers : s.offers a item = true)
    (unrecorded : s.fromRecord env item a.markAt = false) (unlost : s.lost env item a.markAt = false) :
    (item.notice = none ∧ s.isDone item.key = false
        ∧ (env.carriedRow item = false → s.startedKeys.contains item.key = false)
        ∧ (env.carriedRow item = true → s.givenItem item = false)
        ∧ item.key ∈ s.«open» ∧ s.sourceOf a item.key = true)
      ∨ (∃ place, item = outcomeItem item.key place ∧ ArrivalSource.outcome item.key place ∈ a.sources
          ∧ item ∉ s.gave)
      ∨ ∃ call number, item = deadlineItem call number ∧ ArrivalSource.deadline call number ∈ a.sources
          ∧ item ∉ s.gave := by
  have ungivenOf : (item.notice.isSome || item.deadline.isSome) = true → s.givenItem item = false := by
    intro point
    unfold FlowDriverState.lost at unlost
    rw [ite_eq_left point] at unlost
    simp only [Bool.and_eq_false_iff, Bool.not_eq_false'] at unlost
    rcases unlost with ungiven | recorded
    · exact ungiven
    · rw [unrecorded] at recorded; cases recorded
  rcases offers_cases offers with ⟨row, source, _, formed⟩ | ⟨n, r, row, mem, reads, key, _, _, counted⟩
  · obtain ⟨k, r, nt, q, d⟩ := item
    simp only at row
    subst row
    cases nt <;> cases q <;> cases d <;> simp only [ArrivalItem.wellFormed, Bool.false_eq_true] at formed
    · -- a result
      simp only [FlowDriverState.lost, ArrivalsEnv.carriedRow, carriedBelow, Option.isSome_none, Bool.or_self,
        Bool.false_eq_true, ↓reduceIte, Bool.or_eq_false_iff, Bool.and_eq_false_iff, Bool.not_eq_false'] at unlost
      have undone : s.isDone k = false := by
        rcases unlost.2 with undone | recorded
        · exact undone
        · rw [unrecorded] at recorded; cases recorded
      refine Or.inl ⟨rfl, undone, fun _ => unlost.1, fun carried => by simp [ArrivalsEnv.carriedRow, carriedBelow] at carried,
        ?_⟩
      have source : ArrivalSource.result k ∈ a.sources := source
      refine ⟨open_of_queued keys (results a held k (.inl source)) undone, ?_⟩
      simp [FlowDriverState.sourceOf, source]
    · -- a deadline
      simp only [Option.isNone_none, Bool.true_and, beq_iff_eq] at formed
      subst formed
      have ungiven := ungivenOf rfl
      refine Or.inr (Or.inr ⟨_, _, rfl, source, ?_⟩)
      have := (givenItem_uncounted s rfl).symm.trans ungiven
      simpa using this
    · -- a question
      simp only [FlowDriverState.lost, ArrivalsEnv.carriedRow, carriedBelow, Option.isSome_none, Bool.or_self,
        Bool.false_eq_true, ↓reduceIte, Bool.or_eq_false_iff, Bool.and_eq_false_iff, Bool.not_eq_false'] at unlost
      have undone : s.isDone k = false := by
        rcases unlost.2 with undone | recorded
        · exact undone
        · rw [unrecorded] at recorded; cases recorded
      refine Or.inl ⟨rfl, undone, fun _ => unlost.1, fun carried => by simp [ArrivalsEnv.carriedRow, carriedBelow] at carried,
        ?_⟩
      have source : ArrivalSource.asks k ∈ a.sources := source
      refine ⟨open_of_queued keys (results a held k (.inr source)) undone, ?_⟩
      simp [FlowDriverState.sourceOf, source]
    · -- an outcome
      have ungiven := ungivenOf rfl
      refine Or.inr (Or.inl ⟨_, rfl, source, ?_⟩)
      have := (givenItem_uncounted s rfl).symm.trans ungiven
      simpa using this
  · obtain ⟨notice, _, deadline⟩ := counted_fields counted
    unfold FlowDriverState.lost at unlost
    simp only [notice, deadline, Option.isSome_none, Bool.or_self, Bool.false_eq_true, ↓reduceIte] at unlost
    have started : s.isDone item.key = false
        ∧ (env.carriedRow item = false → s.startedKeys.contains item.key = false)
        ∧ (env.carriedRow item = true → s.givenItem item = false) := by
      by_cases carried : env.carriedRow item = true
      · simp only [carried, ↓reduceIte, unrecorded, Bool.not_false, Bool.and_true, Bool.or_eq_false_iff] at unlost
        exact ⟨unlost.2, fun no => absurd carried (by rw [no]; decide), fun _ => unlost.1⟩
      · simp only [carried, Bool.false_eq_true, ↓reduceIte, Bool.or_eq_false_iff, Bool.and_eq_false_iff,
          Bool.not_eq_false'] at unlost
        refine ⟨?_, fun _ => unlost.1, fun yes => absurd yes carried⟩
        rcases unlost.2 with undone | recorded
        · exact undone
        · rw [unrecorded] at recorded; cases recorded
    have undone := started.1
    refine Or.inl ⟨notice, undone, started.2.1, started.2.2, ?_⟩
    have sent := (emitted.rows r mem).sent
    rw [key] at sent
    refine ⟨open_of_queued keys sent undone, ?_⟩
    unfold FlowDriverState.sourceOf FlowDriverState.readsOf
    simp only [Bool.or_eq_true]
    exact Or.inl (Or.inr (List.any_eq_true.mpr ⟨r, mem, by simp [reads, key]⟩))

/-- An `Arrivals` that waits for its next item in the order its items arrive, for none was given
that is the next of one of its sources and not every source ended, waits on a source that may still
give it one: the task of an `EmittedRows` that got every row given, or of a result it did not give,
gave no result yet; or an outcome it did not give was not given. -/
theorem live_waits_open {s : FlowDriverState} (keys : KeysOnce s) (emitted : EmittedAgree s) (gave : GaveAgree s)
    (results : ResultsQueued s) {a : Arrivals} (held : a ∈ s.arrivalsMade) (none : s.gave.find? (s.offers a) = none)
    (notOver : a.sources.all (s.sourceOver a) = false) : s.WaitsOn a := by
  have unoffered : ∀ item, s.givenItem item = true → s.offers a item = false := by
    intro item givenItem
    have mem := (gave item).mpr givenItem
    simpa using List.find?_eq_none.mp none item mem
  obtain ⟨source, mem, notOver⟩ := List.all_eq_false.mp notOver
  cases source with
  | rows id =>
    simp only [FlowDriverState.sourceOver] at notOver
    obtain ⟨r, rMem, bad⟩ := List.all_eq_false.mp (Bool.eq_false_iff.mpr notOver)
    simp only [Bool.or_eq_true, bne_iff_ne, ne_eq, beq_iff_eq, not_or, Decidable.not_not] at bad
    obtain ⟨isId, notEnded⟩ := bad
    have reads : a.reads r = true := by simpa [Arrivals.reads, isId] using mem
    unfold EmittedRows.next at notEnded
    split at notEnded
    · exact absurd rfl notEnded
    · rename_i opened
      have opened : r.state = .«open» := by simpa using opened
      split at notEnded
      · rename_i fresh
        have offered := unoffered { key := r.key, row := some r.taken }
          (by simp [FlowDriverState.givenItem, ArrivalItem.counted, fresh])
        have offers : s.offers a { key := r.key, row := some r.taken } = true := by
          simp only [FlowDriverState.offers, ArrivalItem.wellFormed, Bool.true_and]
          exact List.any_eq_true.mpr ⟨r, rMem, by simp [reads, opened]⟩
        rw [offered] at offers; cases offers
      · split at notEnded
        · exact absurd rfl notEnded
        · rename_i _ over
          have undone : s.isDone r.key = false := by simpa using over
          refine .inl ⟨r.key, open_of_queued keys (emitted.rows r rMem).sent undone, ?_⟩
          unfold FlowDriverState.sourceOf FlowDriverState.readsOf
          simp only [Bool.or_eq_true]
          exact Or.inl (Or.inr (List.any_eq_true.mpr ⟨r, rMem, by simp [reads]⟩))
  | result key =>
    simp only [FlowDriverState.sourceOver] at notOver
    have untaken : ({ key := key } : ArrivalItem) ∉ a.taken := by simpa [List.contains_iff_mem] using notOver
    cases done : s.isDone key
    · exact .inl ⟨key, open_of_queued keys (results a held key (.inl mem)) done,
        by simp [FlowDriverState.sourceOf, mem]⟩
    · have offered := unoffered { key := key } (by simp [FlowDriverState.givenItem, ArrivalItem.counted, done])
      have offers : s.offers a { key := key } = true := by
        simp [FlowDriverState.offers, ArrivalItem.wellFormed, ArrivalItem.source, mem, untaken]
      rw [offered] at offers; cases offers
  | outcome key place =>
    simp only [FlowDriverState.sourceOver] at notOver
    have untaken : outcomeItem key place ∉ a.taken := by simpa [List.contains_iff_mem] using notOver
    refine .inr (.inl ⟨key, place, mem, fun given => ?_⟩)
    have offered := unoffered (outcomeItem key place) (by rw [givenItem_notice s rfl]; simpa using given)
    have offers : s.offers a (outcomeItem key place) = true := by
      simp only [FlowDriverState.offers, outcomeItem, ArrivalItem.wellFormed, ArrivalItem.source, Bool.and_eq_true,
        Bool.not_eq_true']
      exact ⟨rfl, by simpa [List.contains_iff_mem] using mem, by simpa [List.contains_iff_mem, outcomeItem] using untaken⟩
    rw [offered] at offers; cases offers
  | asks key =>
    cases done : s.isDone key
    · exact .inl ⟨key, open_of_queued keys (results a held key (.inr mem)) done,
        by simp [FlowDriverState.sourceOf, mem]⟩
    · simp only [FlowDriverState.sourceOver, done, Bool.true_and] at notOver
      obtain ⟨x, given, bad⟩ := List.all_eq_false.mp (Bool.eq_false_iff.mpr notOver)
      simp only [Bool.or_eq_true, bne_iff_ne, ne_eq, not_or, Decidable.not_not, Bool.not_eq_true] at bad
      obtain ⟨⟨row, isAsks⟩, untaken⟩ := bad
      have row : x.row = Option.none := by simpa using row
      obtain ⟨uncounted, formed⟩ := source_asks row isAsks
      have offered := unoffered x (by rw [givenItem_uncounted s uncounted]; simpa using given)
      have offers : s.offers a x = true := by
        simp only [FlowDriverState.offers, formed, row, isAsks, Bool.true_and, Bool.and_eq_true, Bool.not_eq_true']
        exact ⟨by simpa [List.contains_iff_mem] using mem, by simpa [List.contains_iff_mem] using untaken⟩
      rw [offered] at offers; cases offers
  | deadline call number =>
    simp only [FlowDriverState.sourceOver] at notOver
    have untaken : deadlineItem call number ∉ a.taken := by simpa [List.contains_iff_mem] using notOver
    refine .inr (.inr ⟨call, number, mem, fun given => ?_⟩)
    have offered := unoffered (deadlineItem call number) (by rw [givenItem_uncounted s rfl]; simpa using given)
    have offers : s.offers a (deadlineItem call number) = true := by
      simp only [FlowDriverState.offers, deadlineItem, ArrivalItem.wellFormed, ArrivalItem.source, Bool.and_eq_true,
        Bool.not_eq_true']
      exact ⟨by simp, by simpa [List.contains_iff_mem] using mem, by simpa [List.contains_iff_mem, deadlineItem] using untaken⟩
    rw [offered] at offers; cases offers

/-- A read of an `Arrivals` that waits, waits for an open task. -/
theorem WaitsOpen.nextArrival {s : FlowDriverState} (h : WaitsOpen s) (agree : ArrivalsAgree s) (keys : KeysOnce s)
    (emitted : EmittedAgree s) (gave : GaveAgree s) (results : ResultsQueued s) (env : ArrivalsEnv)
    (call : FlowCallPath) (id : Nat) : WaitsOpen (s.nextArrival env call id).1 := by
  obtain ⟨_, _, f, each, eq⟩ := nextArrival_advanced s env call id
  have kept : ∀ old ∈ s.emittedRows, ∃ r ∈ (s.nextArrival env call id).1.emittedRows, r.id = old.id ∧ r.key = old.key := by
    intro old mem
    refine ⟨f old, by rw [eq]; exact List.mem_map_of_mem mem, ?_⟩
    rcases each old with same | next
    · rw [same]; exact ⟨rfl, rfl⟩
    · rw [next]; exact ⟨(next_kept _ _ _).1, (next_kept _ _ _).2.1⟩
  have opened : (s.nextArrival env call id).1.«open» = s.«open» := by rw [eq]
  have sameGave : (s.nextArrival env call id).1.gave = s.gave := by rw [eq]
  /- Each `Arrivals` that waits after the read waited before it, or is the one read, waiting with a
  witness. -/
  have step : ∀ (a : Arrivals) (change : Arrivals → Arrivals),
      (∀ b, (change b).sources = b.sources ∧ (change b).id = b.id ∧ ((change b).waiting = true → b.id = a.id ∨ change b = b)) →
      (s.nextArrival env call id).1.arrivalsMade = s.arrivalsMade.map change →
      (a ∈ s.arrivalsMade → (change a).waiting = true → (change a).state = .«open» ∧ s.WaitsOn a) →
      a ∈ s.arrivalsMade → WaitsOpen (s.nextArrival env call id).1 := by
    intro a change keeps madeIs witness held b mem waits
    rw [madeIs] at mem
    obtain ⟨b₀, held₀, rfl⟩ := List.mem_map.mp mem
    rcases (keeps b₀).2.2 waits with isA | same
    · have same := agree.same_id held₀ held isA
      subst same
      obtain ⟨state, on⟩ := witness held₀ waits
      exact ⟨state, on.kept kept (keeps b₀).1 (fun key mem => opened ▸ mem) (fun _ _ fresh => sameGave ▸ fresh)⟩
    · rw [same] at waits ⊢
      obtain ⟨state, on⟩ := h b₀ held₀ waits
      exact ⟨state, on.kept kept rfl (fun key mem => opened ▸ mem) (fun _ _ fresh => sameGave ▸ fresh)⟩
  have takeWaits : ∀ (a : Arrivals) (item : ArrivalItem) (follows : Bool), a ∈ s.arrivalsMade →
      s.nextArrival env call id = (s.takeItem env a item follows, .item item) → WaitsOpen (s.nextArrival env call id).1 := by
    intro a item follows held is
    refine step a (fun b => if b.id == a.id then { b with taken := b.taken ++ [item], follows := follows, waiting := false } else b)
      (fun b => ?_) (by rw [is]; rfl) (fun _ waits => by simp at waits) held
    split
    · exact ⟨rfl, rfl, fun waits => nomatch waits⟩
    · exact ⟨rfl, rfl, fun _ => Or.inr rfl⟩
  rcases nextArrival_cases s env call id with ⟨same, _⟩ | ⟨a, found, _, opened', ⟨item, _, _, _, _, is⟩ | ⟨follows, _, _, is⟩
      | ⟨_, item, _, offers, unrecorded, unlost, is⟩⟩
  · rw [same]; exact h
  · exact takeWaits a item true (arrivalsOf_mem found).1 is
  · have held := (arrivalsOf_mem found).1
    rcases liveNext_cases s env a follows with ⟨item, _, is'⟩ | ⟨_, _, is'⟩ | ⟨none, notOver, is'⟩
    · exact takeWaits a item false held (is.trans is')
    · refine step a (fun b => if b.id == a.id then { b with state := .ended, follows := follows, waiting := false } else b)
        (fun b => ?_) (by rw [is, is']; rfl) (fun _ waits => by simp at waits) held
      split
      · exact ⟨rfl, rfl, fun waits => nomatch waits⟩
      · exact ⟨rfl, rfl, fun _ => Or.inr rfl⟩
    · refine step a (fun b => if b.id == a.id then { b with follows := follows, waiting := true } else b)
        (fun b => ?_) (by rw [is, is']; rfl) (fun _ _ => ?_) held
      · split
        · rename_i its; exact ⟨rfl, rfl, fun _ => Or.inl (beq_iff_eq.mp its)⟩
        · exact ⟨rfl, rfl, fun _ => Or.inr rfl⟩
      · simp only [beq_self_eq_true, ↓reduceIte]
        exact ⟨opened', live_waits_open keys emitted gave results held none notOver⟩
  · have held := (arrivalsOf_mem found).1
    have isId := (arrivalsOf_mem found).2
    refine step a (fun b => if b.id == id then { b with waiting := true } else b) (fun b => ?_) (by rw [is]; rfl)
      (fun _ _ => ?_) held
    · split
      · rename_i its; exact ⟨rfl, rfl, fun _ => Or.inl ((beq_iff_eq.mp its).trans isId.symm)⟩
      · exact ⟨rfl, rfl, fun _ => Or.inr rfl⟩
    · simp only [isId, beq_self_eq_true, ↓reduceIte]
      rcases record_waits_open keys emitted results held offers unrecorded unlost
        with ⟨_, _, _, _, keyOpen, has⟩ | ⟨place, isItem, source, ungiven⟩ | ⟨c, n, isItem, source, ungiven⟩
      · exact ⟨opened', .inl ⟨item.key, keyOpen, has⟩⟩
      · exact ⟨opened', .inr (.inl ⟨item.key, place, source, by rw [← isItem]; exact ungiven⟩)⟩
      · exact ⟨opened', .inr (.inr ⟨c, n, source, by rw [← isItem]; exact ungiven⟩)⟩


/-! ## Every record the driver reaches -/

/-- What holds of the `Arrivals` of a record the driver reaches. -/
structure ArrivalsHold (s : FlowDriverState) : Prop where
  agree : ArrivalsAgree s
  gave : GaveAgree s
  results : ResultsQueued s
  waits : WaitsOpen s

theorem ArrivalsHold.quiet {s t : FlowDriverState} (h : ArrivalsHold s) (quiet : Quiet s t) : ArrivalsHold t :=
  ⟨h.agree.keeps quiet.toKeeps, h.gave.quiet quiet, h.results.keeps quiet.toKeeps, h.waits.quiet quiet⟩

/-- A raise of the questions given keeps them holding. -/
theorem ArrivalsHold.raiseAsks {s : FlowDriverState} (h : ArrivalsHold s) (key : Key) (count : Nat) :
    ArrivalsHold (s.raiseAsks key count) :=
  ⟨h.agree.keeps (raiseAsks_keeps s key count), h.gave.raiseAsks key count, h.results.keeps (raiseAsks_keeps s key count),
    h.waits.raiseAsks key count⟩

/-- So does a give of deadlines. -/
theorem ArrivalsHold.due {s : FlowDriverState} (h : ArrivalsHold s) (ds : List Deadline) (reading : Option Time) :
    ArrivalsHold (s.due ds reading) :=
  ⟨h.agree.keeps (due_keeps s ds reading), h.gave.due ds reading, h.results.keeps (due_keeps s ds reading),
    h.waits.due ds reading⟩

theorem Reachable.arrivalsHold {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    ArrivalsHold s := by
  induction h with
  | start =>
    refine ⟨⟨nofun, rfl, nofun, List.Pairwise.nil, nofun, nofun⟩, fun item => ?_, nofun, nofun⟩
    simp only [List.not_mem_nil, false_iff, Bool.not_eq_true]
    unfold FlowDriverState.givenItem
    split
    · split <;> simp [FlowDriverState.rowsGiven, FlowDriverState.isDone]
    · simp
  | createTop _ ih => exact ih.quiet (create_quiet _ none)
  | create up _ _ ih => exact ih.quiet (create_quiet _ _)
  | add call key cancellable _ ih => exact ih.quiet (add_quiet _ call key cancellable)
  | wait call key _ ih => exact ih.quiet (wait_quiet _ call key)
  | waited call stop past _ ih => exact ih.quiet (waited_quiet _ call stop past)
  | @followUp s result _ ih =>
    obtain ⟨t, quiet, eq⟩ := followUp_kept replay s result
    rw [eq]
    exact (ih.quiet quiet).raiseAsks _ _
  | give _ ih => exact ⟨ih.agree.keeps (give_keeps _), ih.gave.give, ih.results.keeps (give_keeps _), ih.waits.give⟩
  | cancelled call _ ih => exact ih.quiet (cancelled_quiet _ call)
  | ended call how _ ih => exact ih.quiet (ended_quiet _ call how)
  | attach _ ih => exact ih.quiet (attach_quiet _)
  | closeStuck ready _ ih => exact ih.quiet (stuck_quiet _ ready)
  | endStuck ready _ ih => exact ih.quiet (endStuck_quiet _ ready)
  | cancelRest _ ih => exact ih.quiet (cancelRest_quiet _)
  | closeRest _ ih => exact ih.quiet (closeRest_quiet _)
  | emitted key _ ih => exact ih.quiet (emitted_quiet _ key)
  | iterate call key _ ih => exact ih.quiet (iterate_quiet _ call key)
  | nextRow call id _ ih => exact ih.quiet (nextRow_quiet _ call id)
  | closeRows id _ ih => exact ih.quiet (closeRows_quiet _ id)
  | arrivals call oracle marks sources reached ih =>
    exact ⟨ih.agree.arrivals reached.ids_distinct.2 reached.ids_distinct.1 call oracle marks sources,
      ih.gave.arrivals call oracle marks sources, ih.results.arrivals call oracle marks sources, ih.waits.arrivals call oracle marks sources⟩
  | addSource id source reached ih =>
    exact ⟨ih.agree.addSource reached.ids_distinct.2 reached.ids_distinct.1 id source, ih.gave.addSource id source,
      ih.results.addSource id source, ih.waits.addSource id source⟩
  | nextArrival env call id reached ih =>
    exact ⟨ih.agree.nextArrival ih.gave reached.ids_distinct.2 env call id, ih.gave.nextArrival env call id,
      ih.results.nextArrival env call id,
      ih.waits.nextArrival ih.agree reached.keys reached.emittedAgree ih.gave ih.results env call id⟩
  | closeArrivals id _ ih => exact ih.quiet (closeArrivals_quiet _ id)
  | started key _ ih => exact ih.quiet (started_quiet _ key)
  | asked key _ ih =>
    exact ⟨ih.agree.keeps (asked_keeps _ key), ih.gave.asked key, ih.results.keeps (asked_keeps _ key), ih.waits.asked key⟩
  | iterateAsks call key _ ih => exact ih.quiet (AsksOnly.quiet (iterateAsks_only _ call key))
  | nextAsk call id _ ih => exact ih.quiet (AsksOnly.quiet (nextAsk_only _ call id))
  | closeAsks id _ ih => exact ih.quiet (AsksOnly.quiet (closeAsks_only _ id))
  | answer key number _ ih => exact ih.quiet (AsksOnly.quiet (answer_only _ key number))
  | awaitOutcome call handle key known _ ih => exact ih.quiet (OutcomesOnly.quiet (awaitOutcome_only _ call handle key known))
  | decided handles known _ ih =>
    exact ⟨ih.agree.keeps (decided_keeps _ handles known), ih.gave.decided handles known,
      ih.results.keeps (decided_keeps _ handles known), ih.waits.decided handles known⟩
  | deadline call time fresh _ ih => exact ih.quiet (deadline_quiet _ call time fresh)
  | tick now _ ih => exact ih.due _ _
  | dueRecorded _ ih => exact ih.due _ _

/-! ## What an `Arrivals` gives -/

/-- While an `Arrivals` follows its record, what it gave is the record's first items. -/
theorem Reachable.follows {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    ∀ a ∈ s.arrivalsMade, a.follows = true → a.taken <+: a.oracle := fun a mem follows =>
  ((h.arrivalsHold.agree.each a mem).inRecord ((h.arrivalsHold.agree.each a mem).following follows))

/-- Every item an `Arrivals` gave was given to the flow code, and is of one of its sources: a
result or an outcome it has as a source (`ArrivalItem.source`), or a row of the task of an
`EmittedRows` it reads. -/
theorem Reachable.taken_given {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    ∀ a ∈ s.arrivalsMade, ∀ item ∈ a.taken, item ∈ s.gave
      ∧ (item.row = none → item.source ∈ a.sources)
      ∧ (item.row.isSome = true → ∃ r ∈ s.emittedRows, a.reads r = true ∧ r.key = item.key) := by
  intro a mem item taken
  have agree := h.arrivalsHold.agree.each a mem
  refine ⟨agree.given item taken, agree.results item taken, fun some => ?_⟩
  obtain ⟨r, held, its⟩ := List.any_eq_true.mp (agree.rows item taken some)
  simp only [Bool.and_eq_true, beq_iff_eq] at its
  exact ⟨r, held, its.1, its.2⟩

/-- No `Arrivals` gave one item twice. -/
theorem Reachable.taken_once {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    ∀ a ∈ s.arrivalsMade, a.taken.Nodup := fun a mem => (h.arrivalsHold.agree.each a mem).once

/-- An `EmittedRows` that an `Arrivals` reads is read by that `Arrivals` alone and is one its flow
call created; no read waits on it; and the rows of its task that the `Arrivals` gave are the last
rows the `EmittedRows` got, in the order they were emitted. -/
theorem Reachable.rows_in_order {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    ∀ a ∈ s.arrivalsMade, ∀ r ∈ s.emittedRows, a.reads r = true →
      rowNumbers r.key a.taken <:+ r.numbers ∧ r.call = a.call ∧ r.waiting = false
        ∧ ∀ b ∈ s.arrivalsMade, b.reads r = true → b = a := by
  intro a mem r held reads
  have hold := h.arrivalsHold.agree
  obtain ⟨call, calm, inOrder⟩ := (hold.each a mem).read r held reads
  refine ⟨by rw [(h.numbers_in_order r held).1]; exact inOrder, call, calm, fun b mb readsB => ?_⟩
  exact hold.same_id mb mem
    (hold.readOnce b mb a mem r.id (by simpa [Arrivals.reads] using readsB) (by simpa [Arrivals.reads] using reads))

/-- An `Arrivals` that followed its record to its end gave the record, whatever order the driver
gave the items in: what it gave is a function of the record alone. -/
theorem Reachable.oracle_determines {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s)
    {a : Arrivals} (mem : a ∈ s.arrivalsMade) (follows : a.follows = true) (whole : a.oracle.length ≤ a.taken.length) :
    a.taken = a.oracle := by
  have prefix_ := h.follows a mem follows
  exact List.IsPrefix.eq_of_length prefix_ (Nat.le_antisymm prefix_.length_le whole)

/-- Two `Arrivals` of one record, of any two records the driver reaches, each with any order of
the items given, that followed it to its end gave the same items in the same order. -/
theorem oracle_determines {replay replay' : List (Key × Nat)} {s s' : FlowDriverState} (h : Reachable replay s)
    (h' : Reachable replay' s') {a a' : Arrivals} (mem : a ∈ s.arrivalsMade) (mem' : a' ∈ s'.arrivalsMade)
    (same : a.oracle = a'.oracle) (follows : a.follows = true) (follows' : a'.follows = true)
    (whole : a.oracle.length ≤ a.taken.length) (whole' : a'.oracle.length ≤ a'.taken.length) : a.taken = a'.taken := by
  rw [h.oracle_determines mem follows whole, h'.oracle_determines mem' follows' whole', same]

theorem arrivalsOf_map {s t : FlowDriverState} (g : Arrivals → Arrivals) (keeps : ∀ b, (g b).id = b.id)
    (madeIs : t.arrivalsMade = s.arrivalsMade.map g) (id : Nat) : t.arrivalsOf id = (s.arrivalsOf id).map g := by
  unfold FlowDriverState.arrivalsOf
  rw [madeIs, List.find?_map]
  have same : ((fun b : Arrivals => b.id == id) ∘ g) = fun b => b.id == id := funext fun b => by simp [keeps b]
  rw [same]

/-- An item an `Arrivals` gives is, while it follows its record, the record's item at its place,
available from the record; it then still follows the record, and the driver records nothing. Else
it is the first item the driver gave that is the next of one of its sources, which it did not give
(`liveNext`): it then no longer follows its record, and the driver records the item with its place.
Either way it gives the item after those it gave. -/
theorem Reachable.nextArrival_item {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s)
    (env : ArrivalsEnv) (call : FlowCallPath) (id : Nat) {a : Arrivals} (found : s.arrivalsOf id = some a)
    {item : ArrivalItem} (gives : (s.nextArrival env call id).2 = .item item) :
    item ∉ a.taken ∧ (
      (a.follows = true ∧ a.oracle[a.taken.length]? = some item ∧ s.offers a item = true ∧ s.fromRecord env item a.markAt = true
        ∧ (s.nextArrival env call id).1.arrivalsOf id
          = some { a with taken := a.taken ++ [item], follows := true, waiting := false }
        ∧ (s.nextArrival env call id).1.arrivalRows = s.arrivalRows)
      ∨ (s.gave.find? (s.offers a) = some item
        ∧ (s.nextArrival env call id).1.arrivalsOf id
          = some { a with taken := a.taken ++ [item], follows := false, waiting := false }
        ∧ (s.nextArrival env call id).1.arrivalRows
          = { call := a.call.id, arrivals := a.number, place := a.taken.length, item := item, mark := env.markOf item }
            :: s.arrivalRows)) := by
  have hold := h.arrivalsHold
  obtain ⟨held, isId⟩ := arrivalsOf_mem found
  have ha := hold.agree.each a held
  /- An item that is the next of a source of `a` is one it did not give. -/
  have fresh : ∀ x, s.offers a x = true → x ∉ a.taken := by
    intro x offers taken
    rcases offers_cases offers with ⟨_, _, untaken, _⟩ | ⟨n, r, row, mem, reads, key, _, at_, _⟩
    · exact untaken taken
    · have listed := mem_rowNumbers taken row
      rw [← key] at listed
      have inRange := ((ha.read r mem reads).2.2).subset listed
      rw [List.mem_range, ← at_] at inRange
      exact Nat.lt_irrefl _ inRange
  have taken : ∀ (fl : Bool), (s.takeItem env a item fl).arrivalsOf id
      = some { a with taken := a.taken ++ [item], follows := fl, waiting := false } := by
    intro fl
    have keeps : ∀ b : Arrivals,
        (if b.id == a.id then { b with taken := b.taken ++ [item], follows := fl, waiting := false } else b).id = b.id :=
      fun b => by split <;> rfl
    rw [arrivalsOf_map (s := s) _ keeps rfl, found]
    simp
  rcases nextArrival_cases s env call id with ⟨_, ended | refused⟩
      | ⟨a', found', _, _, ⟨item', follows, at_, offers, recorded, is⟩ | ⟨fl, _, _, is⟩ | ⟨_, _, _, _, _, _, is⟩⟩
  · rw [ended] at gives; cases gives
  · rw [refused] at gives; cases gives
  · rw [found] at found'
    cases found'
    rw [is] at gives ⊢
    cases gives
    exact ⟨fresh _ offers, Or.inl ⟨follows, at_, offers, recorded, taken true, rfl⟩⟩
  · rw [found] at found'
    cases found'
    rcases liveNext_cases s env a fl with ⟨item', find, is'⟩ | ⟨_, _, is'⟩ | ⟨_, _, is'⟩ <;> rw [is, is'] at gives
    · cases gives
      rw [is, is']
      exact ⟨fresh _ (List.find?_some find), Or.inr ⟨find, taken false, rfl⟩⟩
    · cases gives
    · cases gives
  · rw [is] at gives; cases gives

/-- A read of an `Arrivals` that waits while the `Arrivals` still follows its record, at a place
where the record names an item, waits for that item: it is the next of one of its sources; and, of a
result, a row or a question, a row the run carried was not given, any other did not start in the
current invocation, and its result was not given, so its task is open: given to the queue, with no
result given; of an outcome or a deadline, it was not given. -/
theorem Reachable.waits_undecided {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s)
    (env : ArrivalsEnv) (call : FlowCallPath) (id : Nat) {a : Arrivals} (found : s.arrivalsOf id = some a)
    (waits : (s.nextArrival env call id).2 = .waits)
    (still : ∀ b, (s.nextArrival env call id).1.arrivalsOf id = some b → b.follows = true)
    {item : ArrivalItem} (at_ : a.oracle[a.taken.length]? = some item) :
    s.offers a item = true
      ∧ ((item.notice = none
          ∧ (env.carriedRow item = false → s.startedKeys.contains item.key = false)
        ∧ (env.carriedRow item = true → s.givenItem item = false)
          ∧ s.isDone item.key = false ∧ item.key ∈ s.«open»)
        ∨ (∃ place, item.notice = some place ∧ item ∉ s.gave)
        ∨ ∃ d, item.deadline = some d ∧ item ∉ s.gave) := by
  have hold := h.arrivalsHold
  obtain ⟨held, isId⟩ := arrivalsOf_mem found
  rcases nextArrival_cases s env call id with ⟨_, ended | refused⟩
      | ⟨a', found', _, _, ⟨_, _, _, _, _, is⟩ | ⟨fl, onlyTrue, _, is⟩ | ⟨_, item', at', offers, unrecorded, unlost, is⟩⟩
  · rw [ended] at waits; cases waits
  · rw [refused] at waits; cases waits
  · rw [is] at waits; cases waits
  · rw [found] at found'
    cases found'
    rcases liveNext_cases s env a fl with ⟨_, _, is'⟩ | ⟨_, _, is'⟩ | ⟨_, _, is'⟩ <;> rw [is, is'] at waits
    · cases waits
    · cases waits
    · rw [is, is'] at still
      have after := still { a with follows := fl, waiting := true } (by
        have keeps : ∀ b : Arrivals, (if b.id == a.id then { b with follows := fl, waiting := true } else b).id = b.id :=
          fun b => by split <;> rfl
        rw [arrivalsOf_map (s := s) _ keeps rfl, found]
        simp)
      have past := (onlyTrue after).2
      rw [past] at at_; cases at_
  · rw [found] at found'
    cases found'
    rw [at'] at at_
    cases at_
    rcases record_waits_open h.keys h.emittedAgree hold.results held offers unrecorded unlost
      with ⟨notice, undone, unstarted, ungiven, keyOpen, _⟩ | ⟨place, isItem, _, ungiven⟩ | ⟨c, n, isItem, _, ungiven⟩
    · exact ⟨offers, .inl ⟨notice, unstarted, ungiven, undone, keyOpen⟩⟩
    · exact ⟨offers, .inr (.inl ⟨place, by rw [isItem]; rfl, ungiven⟩)⟩
    · exact ⟨offers, .inr (.inr ⟨(c, n), by rw [isItem]; rfl, ungiven⟩)⟩

/-- An open `Arrivals` with a deadline as a source that was not given keeps a deadline pending. -/
theorem pending_of {s : FlowDriverState} {a : Arrivals} (mem : a ∈ s.arrivalsMade) (opened : a.state = .«open»)
    {call : FlowCallId} {number : Nat} (source : ArrivalSource.deadline call number ∈ a.sources)
    (fresh : deadlineItem call number ∉ s.gave) : s.deadlinePending = true := by
  unfold FlowDriverState.deadlinePending
  refine List.any_eq_true.mpr ⟨a, mem, ?_⟩
  simp only [opened, beq_self_eq_true, Bool.true_and, List.any_eq_true]
  exact ⟨_, source, by simpa [List.contains_iff_mem] using fresh⟩

/-- While a deadline is pending, the driver closes no flow call as stuck. -/
theorem closeStuck_pending {s : FlowDriverState} (pending : s.deadlinePending = true) (ready : Bool) :
    (s.closeStuck ready).2 = false := by
  unfold FlowDriverState.closeStuck
  simp [pending]

/-- Every `Arrivals` that waits is open, and has a source whose task is open, so something may still
answer it (`answerable`), or waits for an outcome, one of its sources, that was not given, or for a
deadline, one of its sources, that was not given, which keeps the driver from closing any flow call
as stuck (`closeStuck`): the clock step gives it once its time passes. -/
theorem Reachable.arrivals_wait_open {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    ∀ a ∈ s.arrivalsMade, a.waiting = true →
      a.state = .«open» ∧ (((∃ key ∈ s.«open», s.sourceOf a key = true) ∧ ∀ ready, s.answerable ready = true)
        ∨ (∃ key place, ArrivalSource.outcome key place ∈ a.sources ∧ outcomeItem key place ∉ s.gave)
        ∨ ((∃ call number, ArrivalSource.deadline call number ∈ a.sources ∧ deadlineItem call number ∉ s.gave)
          ∧ ∀ ready, (s.closeStuck ready).2 = false)) := by
  intro a mem waits
  obtain ⟨opened, on⟩ := h.arrivalsHold.waits a mem waits
  refine ⟨opened, ?_⟩
  rcases on with ⟨key, keyOpen, has⟩ | outcome | ⟨call, number, source, fresh⟩
  · refine .inl ⟨⟨key, keyOpen, has⟩, fun ready => ?_⟩
    have nonempty : s.«open».isEmpty = false := by
      cases opens : s.«open» with
      | nil => rw [opens] at keyOpen; cases keyOpen
      | cons _ _ => rfl
    simp [FlowDriverState.answerable, nonempty]
  · exact .inr (.inl outcome)
  · exact .inr (.inr ⟨⟨call, number, source, fresh⟩, closeStuck_pending (pending_of mem opened source fresh)⟩)

/-- When the driver closes the flow calls that nothing will answer, no `Arrivals` waits, and after
it no `Arrivals` of a flow call it closed waits: an `Arrivals` that waits waits for an open task,
which may still answer it, or for an outcome that was not given. The task of a notice answers its
outcome, by a handing or by its end: so when the task of each outcome not given that an `Arrivals`
has as a source is open (`outcomes`), as the run keeps it (`Pipeline/Pipeline/Arrivals.lean`), an
`Arrivals` that waits for an outcome waits for an open task too. -/
theorem Reachable.stuck_arrivals {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s)
    (outcomes : ∀ a ∈ s.arrivalsMade, ∀ key place, ArrivalSource.outcome key place ∈ a.sources →
      outcomeItem key place ∉ s.gave → key ∈ s.«open»)
    (ready : Bool) (closes : (s.closeStuck ready).2 = true) :
    (∀ a ∈ s.arrivalsMade, a.waiting = false) ∧ ∀ a ∈ (s.closeStuck ready).1.arrivalsMade, a.waiting = false := by
  obtain ⟨_, _, _, _, opened, _, unpending⟩ := closeStuck_quiet closes
  have none : ∀ a ∈ s.arrivalsMade, a.waiting = false := by
    intro a mem
    cases waits : a.waiting
    · rfl
    · obtain ⟨state, on⟩ := h.arrivalsHold.waits a mem waits
      rcases on with ⟨key, keyOpen, _⟩ | ⟨key, place, source, fresh⟩ | ⟨call, number, source, fresh⟩
      · rw [opened] at keyOpen; cases keyOpen
      · have keyOpen := outcomes a mem key place source fresh
        rw [opened] at keyOpen; cases keyOpen
      · rw [pending_of mem state source fresh] at unpending; cases unpending
  refine ⟨none, fun b mem => ?_⟩
  cases waits : b.waiting
  · rfl
  · have back := (stuck_quiet s ready).calm b mem waits
    rw [none b back] at waits; cases waits


/-! ## What closing an `Arrivals` cancels -/

theorem lookup_filter_other {α : Type} (entries : List (Key × α)) {other key : Key} (differ : other ≠ key) :
    (entries.filter (·.1 != key)).lookup other = entries.lookup other := by
  induction entries with
  | nil => rfl
  | cons entry rest ih =>
    obtain ⟨first, value⟩ := entry
    by_cases same : first = key
    · subst same
      have miss : (other == first) = false := by simpa using differ
      simp [List.lookup_cons, miss, ih]
    · have kept : (first != key) = true := by simpa using same
      simp only [List.filter_cons, kept, ↓reduceIte, List.lookup_cons]
      cases other == first
      · exact ih
      · rfl

theorem lookup_filter_self {α : Type} (entries : List (Key × α)) (key : Key) :
    (entries.filter (·.1 != key)).lookup key = none := by
  induction entries with
  | nil => rfl
  | cons entry rest ih =>
    obtain ⟨first, value⟩ := entry
    by_cases same : first = key
    · subst same
      simp [ih]
    · have kept : (first != key) = true := by simpa using same
      have miss : (key == first) = false := by simpa using fun e : key = first => same e.symm
      simp only [List.filter_cons, kept, ↓reduceIte, List.lookup_cons, miss]
      exact ih

/-- Letting go of the tasks of `keys`, in order, cancels each that has a creator and that nothing
waits for, once: the keys it adds to the cancels, in order. -/
theorem letEach_cancels (keys : List Key) (u : FlowDriverState) :
    ∃ added : List Key,
      (u.attached = true → (keys.foldl FlowDriverState.letGo u).cancels = added.reverse ++ u.cancels
          ∧ (keys.foldl FlowDriverState.letGo u).toCancel = u.toCancel)
        ∧ (u.attached = false → (keys.foldl FlowDriverState.letGo u).cancels = u.cancels
          ∧ (keys.foldl FlowDriverState.letGo u).toCancel = u.toCancel ++ added)
        ∧ (∀ key, key ∈ added ↔ key ∈ keys ∧ (u.creators.lookup key).isSome = true ∧ u.waitedFor key = false)
        ∧ (∀ key, (keys.foldl FlowDriverState.letGo u).waitedFor key = u.waitedFor key) := by
  induction keys generalizing u with
  | nil => exact ⟨[], fun _ => ⟨rfl, rfl⟩, fun _ => ⟨rfl, by simp⟩, fun _ => by simp, fun _ => rfl⟩
  | cons key rest ih =>
    simp only [List.foldl_cons]
    rcases letGo_cases u key with same | ⟨creator, unwaited, cancels⟩
    · rw [same]
      obtain ⟨added, attached, loose, iff, waited⟩ := ih u
      refine ⟨added, attached, loose, fun other => ?_, waited⟩
      rw [iff, List.mem_cons]
      constructor
      · rintro ⟨mem, has, free⟩; exact ⟨Or.inr mem, has, free⟩
      · rintro ⟨here | mem, has, free⟩
        · subst here
          exfalso
          have := same
          unfold FlowDriverState.letGo at this
          rw [ite_eq_left (by simp [has, free])] at this
          rcases cancelTask_cases u other with ⟨_, eq⟩ | ⟨_, eq⟩ <;> rw [eq] at this
          · have creators := congrArg FlowDriverState.creators this
            simp only at creators
            have gone : (u.creators.filter (·.1 != other)).lookup other = none := lookup_filter_self _ _
            rw [creators] at gone
            rw [gone] at has; cases has
          · have creators := congrArg FlowDriverState.creators this
            simp only at creators
            have gone : (u.creators.filter (·.1 != other)).lookup other = none := lookup_filter_self _ _
            rw [creators] at gone
            rw [gone] at has; cases has
        · exact ⟨mem, has, free⟩
    · rw [cancels]
      obtain ⟨added, attached, loose, iff, waited⟩ := ih (u.cancelTask key)
      have sameWaited : ∀ k, (u.cancelTask key).waitedFor k = u.waitedFor k := by
        intro k
        rcases cancelTask_cases u key with ⟨_, eq⟩ | ⟨_, eq⟩ <;> rw [eq] <;> rfl
      have creatorsIs : (u.cancelTask key).creators = u.creators.filter (·.1 != key) := by
        rcases cancelTask_cases u key with ⟨_, eq⟩ | ⟨_, eq⟩ <;> rw [eq]
      refine ⟨key :: added, fun yes => ?_, fun no => ?_, fun other => ?_, fun k => (waited k).trans (sameWaited k)⟩
      · rcases cancelTask_cases u key with ⟨_, eq⟩ | ⟨loose', _⟩
        · have attached' : (u.cancelTask key).attached = true := by rw [eq]; exact yes
          obtain ⟨c, t⟩ := attached attached'
          rw [c, t, eq]
          simp
        · rw [yes] at loose'; cases loose'
      · rcases cancelTask_cases u key with ⟨yes, _⟩ | ⟨_, eq⟩
        · rw [no] at yes; cases yes
        · have loose' : (u.cancelTask key).attached = false := by rw [eq]; exact no
          obtain ⟨c, t⟩ := loose loose'
          rw [c, t, eq]
          simp
      · rw [List.mem_cons, iff, List.mem_cons, creatorsIs, sameWaited]
        by_cases here : other = key
        · subst here
          simp [creator, unwaited]
        · rw [lookup_filter_other _ here]
          constructor
          · rintro (same | ⟨mem, has, free⟩)
            · exact absurd same here
            · exact ⟨Or.inr mem, has, free⟩
          · rintro ⟨same | mem, has, free⟩
            · exact absurd same here
            · exact Or.inr ⟨mem, has, free⟩

/-- When flow code closes an `Arrivals`, the driver cancels the task of each source on which the
`Arrivals` still waited, that has a creator and that nothing waits for any more, and nothing else:
the keys it adds to the cancels, each once, in the order of the sources, each given to the queue. -/
theorem Reachable.closeArrivals_cancels {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s)
    (id : Nat) :
    ∃ added : List Key,
      (s.attached = true → (s.closeArrivals id).cancels = added.reverse ++ s.cancels
          ∧ (s.closeArrivals id).toCancel = s.toCancel)
        ∧ (s.attached = false → (s.closeArrivals id).cancels = s.cancels
          ∧ (s.closeArrivals id).toCancel = s.toCancel ++ added)
        ∧ (∀ key, key ∈ added ↔
            (∃ a, s.arrivalsOf id = some a ∧ a.state = .«open» ∧ key ∈ a.sources.filterMap (s.pendingKey a))
              ∧ (s.creators.lookup key).isSome = true ∧ (s.closeArrivals id).waitedFor key = false)
        ∧ ∀ key ∈ added, key ∈ s.queuedKeys := by
  have keys := h.keys
  have queued : ∀ key, (s.creators.lookup key).isSome = true → key ∈ s.queuedKeys := by
    intro key has
    obtain ⟨value, found⟩ := Option.isSome_iff_exists.mp has
    exact (open_queued keys (keys.creators _ (lookup_mem key value s.creators found))).1
  unfold FlowDriverState.closeArrivals
  split
  · rename_i none
    refine ⟨[], fun _ => ⟨rfl, rfl⟩, fun _ => ⟨rfl, by simp⟩, fun key => ?_, fun _ mem => nomatch mem⟩
    simp [none]
  · rename_i a found
    by_cases shut : (a.state != ArrivalsState.«open») = true
    · rw [ite_eq_left shut]
      refine ⟨[], fun _ => ⟨rfl, rfl⟩, fun _ => ⟨rfl, by simp⟩, fun key => ?_, fun _ mem => nomatch mem⟩
      simp only [List.not_mem_nil, false_iff, not_and]
      rintro ⟨b, isB, opened, _⟩
      rw [found] at isB
      cases isB
      simp [opened] at shut
    · rw [ite_eq_right shut]
      obtain ⟨added, attached, loose, iff, waited⟩ := letEach_cancels (a.sources.filterMap (s.pendingKey a)) (s.closedArrivals a)
      refine ⟨added, attached, loose, fun key => ?_, fun key mem => queued key ((iff key).mp mem).2.1⟩
      rw [iff, waited]
      have opened : a.state = .«open» := by simpa using shut
      constructor
      · rintro ⟨mem, has, free⟩; exact ⟨⟨a, found, opened, mem⟩, has, free⟩
      · rintro ⟨⟨b, isB, _, mem⟩, has, free⟩
        rw [show s.arrivalsOf id = some a from found] at isB
        cases isB
        exact ⟨mem, has, free⟩

/-- A flow call that ends cancels nothing by closing its `EmittedRows` and its `Arrivals`: the
keys its end adds to the cancels are each the key of a cancellable task the flow call created or
waited for, and there are none unless it ends `closed`. -/
theorem endCall_cancels (s : FlowDriverState) (call : FlowCallPath) (state : FlowCallState) :
    (∀ key ∈ (s.endCall call state).cancels ++ (s.endCall call state).toCancel, key ∈ s.cancels ++ s.toCancel
        ∨ (state = .closed ∧ ∃ found, s.callOf call = some found ∧ key ∈ found.cancellable))
      ∧ s.cancels <:+ (s.endCall call state).cancels ∧ s.toCancel <+: (s.endCall call state).toCancel := by
  /- Each key that cancelling the unwaited tasks of `keys` adds is one of them. -/
  have each : ∀ (keys : List Key) (u : FlowDriverState),
      (∀ key ∈ (keys.foldl FlowDriverState.cancelUnwaited u).cancels ++ (keys.foldl FlowDriverState.cancelUnwaited u).toCancel,
        key ∈ u.cancels ++ u.toCancel ∨ key ∈ keys)
      ∧ u.cancels <:+ (keys.foldl FlowDriverState.cancelUnwaited u).cancels
      ∧ u.toCancel <+: (keys.foldl FlowDriverState.cancelUnwaited u).toCancel := by
    intro keys
    induction keys with
    | nil => exact fun u => ⟨fun key mem => Or.inl mem, List.suffix_refl _, List.prefix_refl _⟩
    | cons first rest ih =>
      intro u
      simp only [List.foldl_cons]
      obtain ⟨within, cancels, toCancel⟩ := ih (u.cancelUnwaited first)
      have step : (∀ key ∈ (u.cancelUnwaited first).cancels ++ (u.cancelUnwaited first).toCancel,
            key ∈ u.cancels ++ u.toCancel ∨ key = first)
          ∧ u.cancels <:+ (u.cancelUnwaited first).cancels ∧ u.toCancel <+: (u.cancelUnwaited first).toCancel := by
        rcases cancelUnwaited_cases u first with eq | ⟨_, _, _, eq⟩ | ⟨_, _, _, eq⟩ <;> rw [eq]
        · exact ⟨fun key mem => Or.inl mem, List.suffix_refl _, List.prefix_refl _⟩
        · refine ⟨fun key mem => ?_, List.suffix_cons _ _, List.prefix_refl _⟩
          simp only [List.cons_append, List.mem_cons] at mem
          rcases mem with same | old
          · exact Or.inr same
          · exact Or.inl old
        · refine ⟨fun key mem => ?_, List.suffix_refl _, List.prefix_append _ _⟩
          rw [← List.append_assoc] at mem
          rcases List.mem_append.mp mem with old | new
          · exact Or.inl old
          · exact Or.inr (List.mem_singleton.mp new)
      refine ⟨fun key mem => ?_, step.2.1.trans cancels, step.2.2.trans toCancel⟩
      rcases within key mem with old | later
      · rcases step.1 key old with older | here
        · exact Or.inl older
        · exact Or.inr (List.mem_cons.mpr (Or.inl here))
      · exact Or.inr (List.mem_cons_of_mem _ later)
  unfold FlowDriverState.endCall
  split
  · exact ⟨fun key mem => Or.inl mem, List.suffix_refl _, List.prefix_refl _⟩
  · rename_i found isFound
    by_cases over : (found.state != FlowCallState.running) = true
    · rw [ite_eq_left over]
      exact ⟨fun key mem => Or.inl mem, List.suffix_refl _, List.prefix_refl _⟩
    · rw [ite_eq_right over]
      dsimp only
      by_cases closed : (state == FlowCallState.closed) = true
      · rw [ite_eq_left closed]
        obtain ⟨within, cancels, toCancel⟩ := each (found.cancellable.mergeSort fun a b => decide (a ≤ b))
          { (s.setCall call fun c => { c with state := state }) with
            running := s.running - 1, emittedRows := closeRowsOf s.emittedRows call,
            arrivalsMade := closeArrivalsOf s.arrivalsMade call, asksMade := closeAsksOf s.asksMade call }
        refine ⟨fun key mem => ?_, cancels, toCancel⟩
        rcases within key mem with old | sorted
        · exact Or.inl old
        · exact Or.inr ⟨by simpa using closed, found, isFound, (List.mergeSort_perm _ _).subset sorted⟩
      · rw [ite_eq_right closed]
        exact ⟨fun key mem => Or.inl mem, List.suffix_refl _, List.prefix_refl _⟩


/-! ## What the calls of an `Arrivals` give the queue -/

theorem nextArrival_grows (s : FlowDriverState) (env : ArrivalsEnv) (call : FlowCallPath) (id : Nat) :
    Grows s (s.nextArrival env call id).1 := by
  obtain ⟨_, _, _, _, eq⟩ := nextArrival_advanced s env call id
  rw [eq]
  exact Grows.same rfl rfl rfl

theorem nextArrival_sent (s : FlowDriverState) (env : ArrivalsEnv) (call : FlowCallPath) (id : Nat) :
    (s.nextArrival env call id).1.sent = s.sent := by
  obtain ⟨_, _, _, _, eq⟩ := nextArrival_advanced s env call id
  rw [eq]

theorem letEach_grows (s : FlowDriverState) (keys : List Key) :
    Grows s (keys.foldl FlowDriverState.letGo s) ∧ (keys.foldl FlowDriverState.letGo s).sent = s.sent := by
  induction keys generalizing s with
  | nil => exact ⟨Grows.refl s, rfl⟩
  | cons key rest ih =>
    have step : Grows s (s.letGo key) ∧ (s.letGo key).sent = s.sent := by
      rcases letGo_cases s key with eq | ⟨_, _, eq⟩ <;> rw [eq]
      · exact ⟨Grows.refl s, rfl⟩
      · exact ⟨cancelTask_grows s key, cancelTask_sent s key⟩
    obtain ⟨grows, sent⟩ := ih (s.letGo key)
    exact ⟨step.1.trans grows, sent.trans step.2⟩

theorem closeArrivals_grows (s : FlowDriverState) (id : Nat) :
    Grows s (s.closeArrivals id) ∧ (s.closeArrivals id).sent = s.sent := by
  rcases closeArrivals_cases s id with eq | ⟨a, _, _, eq⟩ <;> rw [eq]
  · exact ⟨Grows.refl s, rfl⟩
  · obtain ⟨grows, sent⟩ := letEach_grows (s.closedArrivals a) (a.sources.filterMap (s.pendingKey a))
    exact ⟨(Grows.same (s := s) (t := s.closedArrivals a) rfl rfl rfl).trans grows, sent⟩

theorem addSource_grows (s : FlowDriverState) (id : Nat) (source : ArrivalSource) : Grows s (s.addSource id source) := by
  rcases addSource_cases s id source with eq | ⟨a, key, _, _, _, _, ⟨_, eq⟩ | ⟨_, eq⟩⟩ <;> rw [eq]
  · exact Grows.refl s
  · exact (Grows.same (s := s) (t := s.setArrivals id fun b => { b with sources := b.sources ++ [source], waiting := false }) rfl rfl rfl).trans
      ((ownWaited_grows _ _ _).trans (enqueue_grows _ _))
  · exact Grows.same (s := s) (t := s.setArrivals id fun b => { b with sources := b.sources ++ [source], waiting := false }) rfl rfl rfl

theorem addEach_grows (s : FlowDriverState) (id : Nat) (sources : List ArrivalSource) :
    Grows s (sources.foldl (fun t source => t.addSource id source) s) := by
  induction sources generalizing s with
  | nil => exact Grows.refl s
  | cons source rest ih => exact (addSource_grows s id source).trans (ih _)

theorem arrivals_grows (s : FlowDriverState) (call : FlowCallPath) (oracle : List ArrivalItem) (marks : List (Option ArrivalMark))
    (sources : List ArrivalSource) : Grows s (s.arrivals call oracle marks sources).1 := by
  rcases arrivals_cases s call oracle marks sources with ⟨eq, _⟩ | ⟨found, _, eq⟩ <;> rw [eq]
  · exact Grows.refl s
  · exact (Grows.same (s := s) (t := s.openArrivals call oracle marks found.arrivals) rfl rfl rfl).trans (addEach_grows _ _ _)

/-- A source whose task the driver queued, or whose result it gave, gives the queue nothing: the
driver queues each task once. -/
theorem addSource_sent (s : FlowDriverState) (id : Nat) (source : ArrivalSource)
    (known : source.ofTask = true → ∀ key, s.sourceKey source = some key → key ∈ s.queuedKeys ∨ s.isDone key = true) :
    (s.addSource id source).sent = s.sent ∧ (s.addSource id source).queuedKeys = s.queuedKeys
      ∧ (s.addSource id source).done = s.done := by
  rcases addSource_cases s id source with eq | ⟨a, key, _, keyed, _, _, ⟨task, eq⟩ | ⟨_, eq⟩⟩ <;> rw [eq]
  · exact ⟨rfl, rfl, rfl⟩
  rotate_left
  · exact ⟨rfl, rfl, rfl⟩
  · let u := (s.setArrivals id fun b => { b with sources := b.sources ++ [source], waiting := false }).ownWaited (some a.call) key
    have uKnown : key ∈ u.queuedKeys ∨ u.isDone key = true := by
      have frame := ownWaited_frame (s.setArrivals id fun b => { b with sources := b.sources ++ [source], waiting := false }) (some a.call) key
      rw [frame.isDone, (ownWaited_keys _ _ _).1]
      exact known task key keyed
    rcases enqueue_cases u key with ⟨same, _⟩ | ⟨fresh, undone, _, _⟩ | ⟨fresh, undone, _, _⟩
    · rw [same]
      have frame := ownWaited_frame (s.setArrivals id fun b => { b with sources := b.sources ++ [source], waiting := false }) (some a.call) key
      exact ⟨(ownWaited_keys _ _ _).2, (ownWaited_keys _ _ _).1, frame.done⟩
    all_goals
      rcases uKnown with queued | done
      · exact absurd queued fresh
      · rw [undone] at done; cases done

theorem sourceKey_addSource (s : FlowDriverState) (id : Nat) (source : ArrivalSource) (other : ArrivalSource) :
    (s.addSource id source).sourceKey other = s.sourceKey other := by
  cases other with
  | rows i => simp [FlowDriverState.sourceKey, (addSource_rows s id source).1]
  | result key => rfl
  | outcome key place => rfl
  | asks key => rfl
  | deadline call number => rfl

theorem addEach_sent (s : FlowDriverState) (id : Nat) (sources : List ArrivalSource)
    (known : ∀ source ∈ sources, source.ofTask = true → ∀ key, s.sourceKey source = some key →
      key ∈ s.queuedKeys ∨ s.isDone key = true) :
    (sources.foldl (fun t source => t.addSource id source) s).sent = s.sent := by
  induction sources generalizing s with
  | nil => rfl
  | cons source rest ih =>
    simp only [List.foldl_cons]
    obtain ⟨sent, queued, done⟩ := addSource_sent s id source (known source List.mem_cons_self)
    rw [ih _ fun other mem task key keyed => ?_, sent]
    rw [sourceKey_addSource] at keyed
    rw [queued]
    simp only [FlowDriverState.isDone, done]
    exact known other (List.mem_cons_of_mem _ mem) task key keyed

theorem arrivals_sent (s : FlowDriverState) (call : FlowCallPath) (oracle : List ArrivalItem) (marks : List (Option ArrivalMark))
    (sources : List ArrivalSource)
    (known : ∀ source ∈ sources, source.ofTask = true → ∀ key, s.sourceKey source = some key →
      key ∈ s.queuedKeys ∨ s.isDone key = true) :
    (s.arrivals call oracle marks sources).1.sent = s.sent := by
  rcases arrivals_cases s call oracle marks sources with ⟨eq, _⟩ | ⟨found, _, eq⟩ <;> rw [eq]
  exact addEach_sent (s.openArrivals call oracle marks found.arrivals) _ _ known

theorem nextArrival_queuedKeys (s : FlowDriverState) (env : ArrivalsEnv) (call : FlowCallPath) (id : Nat) :
    (s.nextArrival env call id).1.queuedKeys = s.queuedKeys := by
  obtain ⟨_, _, _, _, eq⟩ := nextArrival_advanced s env call id
  rw [eq]

theorem letEach_queuedKeys (s : FlowDriverState) (keys : List Key) :
    (keys.foldl FlowDriverState.letGo s).queuedKeys = s.queuedKeys := by
  induction keys generalizing s with
  | nil => rfl
  | cons key rest ih =>
    have step : (s.letGo key).queuedKeys = s.queuedKeys := by
      rcases letGo_cases s key with eq | ⟨_, _, eq⟩ <;> rw [eq]
      exact cancelTask_queuedKeys s key
    exact (ih (s.letGo key)).trans step

theorem closeArrivals_queuedKeys (s : FlowDriverState) (id : Nat) :
    (s.closeArrivals id).queuedKeys = s.queuedKeys := by
  rcases closeArrivals_cases s id with eq | ⟨a, _, _, eq⟩ <;> rw [eq]
  exact letEach_queuedKeys (s.closedArrivals a) (a.sources.filterMap (s.pendingKey a))

theorem addEach_queuedKeys (s : FlowDriverState) (id : Nat) (sources : List ArrivalSource)
    (known : ∀ source ∈ sources, source.ofTask = true → ∀ key, s.sourceKey source = some key →
      key ∈ s.queuedKeys ∨ s.isDone key = true) :
    (sources.foldl (fun t source => t.addSource id source) s).queuedKeys = s.queuedKeys := by
  induction sources generalizing s with
  | nil => rfl
  | cons source rest ih =>
    simp only [List.foldl_cons]
    obtain ⟨_, queued, done⟩ := addSource_sent s id source (known source List.mem_cons_self)
    rw [ih _ fun other mem task key keyed => ?_, queued]
    rw [sourceKey_addSource] at keyed
    rw [queued]
    simp only [FlowDriverState.isDone, done]
    exact known other (List.mem_cons_of_mem _ mem) task key keyed

theorem arrivals_queuedKeys (s : FlowDriverState) (call : FlowCallPath) (oracle : List ArrivalItem)
    (marks : List (Option ArrivalMark)) (sources : List ArrivalSource)
    (known : ∀ source ∈ sources, source.ofTask = true → ∀ key, s.sourceKey source = some key →
      key ∈ s.queuedKeys ∨ s.isDone key = true) :
    (s.arrivals call oracle marks sources).1.queuedKeys = s.queuedKeys := by
  rcases arrivals_cases s call oracle marks sources with ⟨eq, _⟩ | ⟨found, _, eq⟩ <;> rw [eq]
  exact addEach_queuedKeys (s.openArrivals call oracle marks found.arrivals) _ _ known

/-- The task of a source of an `EmittedRows` was given to the queue, or its result was given. -/
theorem Reachable.rows_known {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) (id : Nat) (key : Key)
    (keyed : s.sourceKey (.rows id) = some key) : key ∈ s.queuedKeys ∨ s.isDone key = true := by
  simp only [FlowDriverState.sourceKey, Option.map_eq_some_iff] at keyed
  obtain ⟨rows, found, rfl⟩ := keyed
  exact (h.emittedAgree.rows rows (List.mem_of_find?_eq_some found)).sent


/-! ## The rows the driver records, and the records it gives -/

/-- `t` records every row `s` did, with any new ones at its head, and each `Arrivals` of `t` is one
of `s` in its flow call, its number, its record and its marks, or one whose record and marks are
what `record` and `marks` hold for its flow call and number. -/
def Recorded (record : FlowCallPath → Nat → List ArrivalItem) (marks : FlowCallPath → Nat → List (Option ArrivalMark))
    (s t : FlowDriverState) : Prop :=
  s.arrivalRows <:+ t.arrivalRows
    ∧ ∀ a ∈ t.arrivalsMade,
      (∃ b ∈ s.arrivalsMade, b.call = a.call ∧ b.number = a.number ∧ b.oracle = a.oracle ∧ b.marks = a.marks)
      ∨ (a.oracle = record a.call a.number ∧ a.marks = marks a.call a.number)

theorem Recorded.trans {record : FlowCallPath → Nat → List ArrivalItem} {marks : FlowCallPath → Nat → List (Option ArrivalMark)}
    {s t u : FlowDriverState} (first : Recorded record marks s t) (second : Recorded record marks t u) :
    Recorded record marks s u := by
  refine ⟨first.1.trans second.1, fun a mem => ?_⟩
  rcases second.2 a mem with ⟨b, held, call, number, oracle, marked⟩ | given
  · rcases first.2 b held with ⟨c, held', call', number', oracle', marked'⟩ | given
    · exact Or.inl ⟨c, held', call'.trans call, number'.trans number, oracle'.trans oracle, marked'.trans marked⟩
    · exact Or.inr ⟨by rw [← oracle, given.1, call, number], by rw [← marked, given.2, call, number]⟩
  · exact Or.inr given

theorem Keeps.recorded {s t : FlowDriverState} (keeps : Keeps s t) (record : FlowCallPath → Nat → List ArrivalItem)
    (marks : FlowCallPath → Nat → List (Option ArrivalMark)) : Recorded record marks s t := by
  refine ⟨by rw [keeps.records]; exact List.suffix_refl _, fun a mem => Or.inl ?_⟩
  obtain ⟨b, held, same⟩ := core_mem keeps.cores mem
  obtain ⟨_, call, number, _, _, oracle, _, marked⟩ := core_eq same
  exact ⟨b, held, call, number, oracle, marked⟩

theorem addSource_recorded (s : FlowDriverState) (id : Nat) (source : ArrivalSource)
    (record : FlowCallPath → Nat → List ArrivalItem)
    (marks : FlowCallPath → Nat → List (Option ArrivalMark)) : Recorded record marks s (s.addSource id source) := by
  have joined : Recorded record marks s
      (s.setArrivals id fun b => { b with sources := b.sources ++ [source], waiting := false }) := by
    refine ⟨List.suffix_refl _, fun b mem => Or.inl ?_⟩
    obtain ⟨b₀, held, rfl⟩ := List.mem_map.mp mem
    refine ⟨b₀, held, ?_⟩
    split <;> exact ⟨rfl, rfl, rfl, rfl⟩
  rcases addSource_cases s id source with eq | ⟨a, key, _, _, _, _, ⟨_, eq⟩ | ⟨_, eq⟩⟩ <;> rw [eq]
  · exact (Keeps.refl s).recorded record marks
  · exact joined.trans (((ownWaited_quiet _ _ key).trans (enqueue_quiet _ key)).toKeeps.recorded record marks)
  · exact joined

theorem addEach_recorded (s : FlowDriverState) (id : Nat) (sources : List ArrivalSource)
    (record : FlowCallPath → Nat → List ArrivalItem)
    (marks : FlowCallPath → Nat → List (Option ArrivalMark)) :
    Recorded record marks s (sources.foldl (fun t source => t.addSource id source) s) := by
  induction sources generalizing s with
  | nil => exact (Keeps.refl s).recorded record marks
  | cons source rest ih => exact (addSource_recorded s id source record marks).trans (ih _)

/-- A new `Arrivals` is given the record of its flow call and number. -/
theorem arrivals_recorded (s : FlowDriverState) (call : FlowCallPath) (sources : List ArrivalSource)
    (record : FlowCallPath → Nat → List ArrivalItem)
    (marks : FlowCallPath → Nat → List (Option ArrivalMark)) :
    Recorded record marks s (s.arrivals call (record call (s.nextNumber call)) (marks call (s.nextNumber call)) sources).1 := by
  rcases arrivals_cases s call (record call (s.nextNumber call)) (marks call (s.nextNumber call)) sources with ⟨eq, _⟩ | ⟨found, is, eq⟩ <;> rw [eq]
  · exact (Keeps.refl s).recorded record marks
  · refine Recorded.trans (t := s.openArrivals call (record call (s.nextNumber call)) (marks call (s.nextNumber call)) found.arrivals)
      ⟨List.suffix_refl _, fun a mem => ?_⟩ (addEach_recorded _ _ _ record marks)
    rcases List.mem_append.mp mem with old | new
    · exact Or.inl ⟨a, old, rfl, rfl, rfl, rfl⟩
    · simp only [List.mem_singleton] at new
      subst new
      exact Or.inr ⟨by rw [nextNumber_found is], by rw [nextNumber_found is]⟩

theorem nextArrival_recorded (s : FlowDriverState) (env : ArrivalsEnv) (call : FlowCallPath) (id : Nat)
    (record : FlowCallPath → Nat → List ArrivalItem)
    (marks : FlowCallPath → Nat → List (Option ArrivalMark)) : Recorded record marks s (s.nextArrival env call id).1 := by
  obtain ⟨g, keeps, madeIs⟩ := nextArrival_made s env call id
  refine ⟨?_, fun a mem => Or.inl ?_⟩
  · rcases nextArrival_cases s env call id with ⟨eq, _⟩ | ⟨a, _, _, _, ⟨item, _, _, _, _, eq⟩ | ⟨follows, _, _, eq⟩
        | ⟨_, _, _, _, _, _, eq⟩⟩
    · rw [eq]; exact List.suffix_refl _
    · rw [eq]; exact List.suffix_refl _
    · rw [eq]
      rcases liveNext_cases s env a follows with ⟨item, _, eq'⟩ | ⟨_, _, eq'⟩ | ⟨_, _, eq'⟩ <;> rw [eq']
      · exact List.suffix_cons _ _
      · exact List.suffix_refl _
      · exact List.suffix_refl _
    · rw [eq]; exact List.suffix_refl _
  · rw [madeIs] at mem
    obtain ⟨b, held, rfl⟩ := List.mem_map.mp mem
    obtain ⟨_, _, call', number, oracle, marked⟩ := keeps b
    exact ⟨b, held, call'.symm, number.symm, oracle.symm, marked.symm⟩

/-- What a read of an `Arrivals` records: no row, or the one item it gave while it did not follow its
record. -/
theorem nextArrival_rows (s : FlowDriverState) (env : ArrivalsEnv) (call : FlowCallPath) (id : Nat) :
    (s.nextArrival env call id).1.arrivalRows = s.arrivalRows
      ∨ ∃ row, (s.nextArrival env call id).1.arrivalRows = row :: s.arrivalRows := by
  rcases nextArrival_cases s env call id with ⟨eq, _⟩ | ⟨a, _, _, _, ⟨item, _, _, _, _, eq⟩ | ⟨follows, _, _, eq⟩
      | ⟨_, _, _, _, _, _, eq⟩⟩
  · rw [eq]; exact Or.inl rfl
  · rw [eq]; exact Or.inl rfl
  · rw [eq]
    rcases liveNext_cases s env a follows with ⟨item, _, eq'⟩ | ⟨_, _, eq'⟩ | ⟨_, _, eq'⟩ <;> rw [eq']
    · exact Or.inr ⟨_, rfl⟩
    · exact Or.inl rfl
    · exact Or.inl rfl
  · rw [eq]; exact Or.inl rfl

end FlowDriverState

/-- info: 'Contraagent.FlowDriverState.Reachable.arrivalsHold' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.arrivalsHold

/-- info: 'Contraagent.FlowDriverState.Reachable.follows' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.follows

/-- info: 'Contraagent.FlowDriverState.Reachable.taken_given' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.taken_given

/-- info: 'Contraagent.FlowDriverState.Reachable.taken_once' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.taken_once

/-- info: 'Contraagent.FlowDriverState.Reachable.rows_in_order' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.rows_in_order

/-- info: 'Contraagent.FlowDriverState.oracle_determines' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.oracle_determines

/-- info: 'Contraagent.FlowDriverState.Reachable.nextArrival_item' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.nextArrival_item

/-- info: 'Contraagent.FlowDriverState.Reachable.waits_undecided' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.waits_undecided

/-- info: 'Contraagent.FlowDriverState.Reachable.arrivals_wait_open' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.arrivals_wait_open

/-- info: 'Contraagent.FlowDriverState.Reachable.stuck_arrivals' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.stuck_arrivals

/-- info: 'Contraagent.FlowDriverState.Reachable.closeArrivals_cancels' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.closeArrivals_cancels

/-- info: 'Contraagent.FlowDriverState.endCall_cancels' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.endCall_cancels

end Contraagent
