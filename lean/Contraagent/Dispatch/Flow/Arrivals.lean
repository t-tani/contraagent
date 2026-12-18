import Contraagent.Dispatch.Flow.Readers
import Contraagent.Dispatch.Flow.Calls
import Contraagent.Runs.Arrivals.Record

/-!
# An `Arrivals` follows its record, then the order in which its items arrive

Flow code reads the items of several sources through an `Arrivals`: of a task, its rows and its
questions as the task sends them, then its result; the outcomes of notices flow code sent tasks; and
deadlines. The driver gives the flow code each item, a row in `giveRow`, a question in `giveAsk`, a
result in `got`, an outcome in `decided` and a deadline in `due`, and keeps them in that order
(`gave`). An `Arrivals` follows the record it was given while the record's item at its place is
available from the record, and gives the first item given that it did not give once it no longer
follows it.

`Reachable.follows`: while an `Arrivals` follows its record, what it gave is the record's first
items. So one that followed its record to its end gave the record, whatever order the driver gave
the items in (`Reachable.oracle_determines`, and `oracle_determines` of two records the driver
reaches with any results, rows and orders): what it gave is a function of the record alone. Any
order in which its items could arrive is one an `Arrivals` may give; the record is one of them,
and it gives each of its items once that item was given to the flow code.

`Reachable.taken_given`, `Reachable.taken_once`: every item an `Arrivals` gave was given to the flow
code, and is of one of its sources (`ArrivalItem.source`): a row, a question or the result of a task
it has as a source, or an outcome or a deadline it has as a source; it gave none twice.
`Reachable.rows_in_order`: of each task, the rows and the questions it gave are the first of those
given to the flow code (`itemsOf`), each once, in the order the driver gave them, as a reader of the
task gives them. `Reachable.result_after_items`: it gives a task's result only after every row and
every question of the task given to the flow code, and none of them after it.

`Reachable.nextArrival_item`: an item an `Arrivals` gives is, while it follows its record, the
record's item at its place, available from the record, and it then still follows the record and
the driver records nothing; else it is the first item the driver gave that is the next of one of
its sources, which it did not give, and the driver records it with its place
(`arrivalRows`).

`Reachable.waits_undecided`: a read that waits while the `Arrivals` still follows its record waits
for the record's item at its place: the item is the next of one of its sources; of a row, a question
or a result, its task did not start in the current invocation and gave no result, so the task is
open, given to the queue with no result given; of an outcome or a deadline, it was not given.
`Reachable.arrivals_wait_open`: every `Arrivals` that waits has a task source whose task is open, or
an outcome or a deadline source that was not given (`WaitsOn`), for a give of an item of a task wakes
each `Arrivals` that waits with the task as a source, and a give of an outcome or a deadline each that
waits with it as a source. So when the driver closes the flow calls that nothing will answer, and the
task of each outcome not given that an `Arrivals` has as a source is open, no `Arrivals` waits, and
the closed flow calls' `Arrivals` no longer wait (`Reachable.stuck_arrivals`), as the other waits. The
driver does not know that a notice's task answers its outcome; the run does, and gives that
hypothesis (`Pipeline/Pipeline/Arrivals.lean`'s `Reachable.closeStuck_arrivals`). A deadline that was
not given keeps the driver from closing any flow call as stuck (`closeStuck_pending`).

`Reachable.closeArrivals_cancels`: closing an `Arrivals` cancels the task of each task source whose
result it did not give, that has a creator and that nothing waits for any more, and nothing else;
each once, and each a task given to the queue. An outcome or a deadline source cancels nothing: it is
no wait for a task. `endCall_cancels`: the end of a flow call cancels nothing by closing its readers
and its `Arrivals`: what it cancels is of the tasks the flow call created or waited for, once it ends
`closed`.

The record each `Arrivals` keeps of its rows holds in every record the driver reaches
(`ArrivalsAgree.record`): what is read of the record it was given and the rows the driver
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

/-- Whether the driver recorded a row of the `Arrivals` `a`: an item it gave while it did not
follow its record. -/
def wrote (s : FlowDriverState) (a : Arrivals) : Bool :=
  s.arrivalRows.any fun row => row.call == a.call.id && row.arrivals == a.number

/-- `t` keeps of `s` what the `Arrivals` depend on: every `Arrivals` but whether it is open and
whether it waits, the rows recorded of them, how many each flow call created; the items given, with
more after them, and of a task whose result was given, its rows and its questions given; the keys
queued, and the results given. -/
structure Keeps (s t : FlowDriverState) : Prop where
  cores : t.arrivalsMade.map (·.core) = s.arrivalsMade.map (·.core)
  arrivalsIds : t.arrivalsIds = s.arrivalsIds
  records : t.arrivalRows = s.arrivalRows
  numbers : ∀ path, t.nextNumber path = s.nextNumber path
  gave : s.gave <+: t.gave
  items : ∀ key, ({ key := key } : ArrivalItem) ∈ s.gave → t.itemsOf key = s.itemsOf key
  queued : ∀ key ∈ s.queuedKeys, key ∈ t.queuedKeys
  done : ∀ key, s.isDone key = true → t.isDone key = true

/-- `t` keeps what `Keeps` says of `s`, and gives nothing: the same items given, the same rows and
questions given, the same results given, no key less open, and no `Arrivals` that waits but those
that waited, as they were. -/
structure Quiet (s t : FlowDriverState) : Prop extends Keeps s t where
  sameGave : t.gave = s.gave
  given : t.emittedGiven = s.emittedGiven
  sameDone : t.done = s.done
  opened : ∀ key ∈ s.«open», key ∈ t.«open»
  calm : ∀ b ∈ t.arrivalsMade, b.waiting = true → b ∈ s.arrivalsMade
  dueGiven : t.dueGiven = s.dueGiven
  asked : t.asksGiven = s.asksGiven

theorem Keeps.refl (s : FlowDriverState) : Keeps s s :=
  ⟨rfl, rfl, rfl, fun _ => rfl, List.prefix_refl _, fun _ _ => rfl, fun _ mem => mem, fun _ done => done⟩

theorem Keeps.trans {s t u : FlowDriverState} (first : Keeps s t) (second : Keeps t u) : Keeps s u :=
  ⟨second.cores.trans first.cores, second.arrivalsIds.trans first.arrivalsIds,
    second.records.trans first.records, fun path => (second.numbers path).trans (first.numbers path),
    first.gave.trans second.gave,
    fun key mem => (second.items key (first.gave.subset mem)).trans (first.items key mem),
    fun key mem => second.queued key (first.queued key mem), fun key done => second.done key (first.done key done)⟩

theorem Quiet.refl (s : FlowDriverState) : Quiet s s :=
  ⟨Keeps.refl s, rfl, rfl, rfl, fun _ mem => mem, fun _ mem _ => mem, rfl, rfl⟩

/-- A call about the questions the poll took changes nothing an `Arrivals` reads. -/
theorem AsksOnly.quiet {s t : FlowDriverState} (only : AsksOnly s t) : Quiet s t := by
  rw [only]; exact { Quiet.refl s with }

theorem OutcomesOnly.quiet {s t : FlowDriverState} (only : OutcomesOnly s t) : Quiet s t := by
  rw [only]; exact { Quiet.refl s with }

theorem Quiet.trans {s t u : FlowDriverState} (first : Quiet s t) (second : Quiet t u) : Quiet s u :=
  ⟨first.toKeeps.trans second.toKeeps, second.sameGave.trans first.sameGave, second.given.trans first.given,
    second.sameDone.trans first.sameDone, fun key mem => second.opened key (first.opened key mem),
    fun b mem waits => first.calm b (second.calm b mem waits) waits, second.dueGiven.trans first.dueGiven,
    second.asked.trans first.asked⟩

/-- A call that changes each `Arrivals` only in whether it is open and whether it waits, so that
one that waits after it is one that waited before it, and of what the `Arrivals` depend on and what
is given nothing else, is quiet. -/
theorem Quiet.of {s t : FlowDriverState}
    (made : ∃ g : Arrivals → Arrivals, (∀ a, (g a).core = a.core ∧ ((g a).waiting = true → g a = a))
      ∧ t.arrivalsMade = s.arrivalsMade.map g)
    (arrivalsIds : t.arrivalsIds = s.arrivalsIds) (records : t.arrivalRows = s.arrivalRows)
    (numbers : ∀ path, t.nextNumber path = s.nextNumber path)
    (gave : t.gave = s.gave) (given : t.emittedGiven = s.emittedGiven) (done : t.done = s.done)
    (queued : ∀ key ∈ s.queuedKeys, key ∈ t.queuedKeys) (opened : ∀ key ∈ s.«open», key ∈ t.«open»)
    (due : t.dueGiven = s.dueGiven := by rfl) (asked : t.asksGiven = s.asksGiven := by rfl) : Quiet s t := by
  obtain ⟨g, keeps, madeIs⟩ := made
  refine ⟨⟨?_, arrivalsIds, records, numbers, by rw [gave]; exact List.prefix_refl _,
    fun key _ => by simp only [FlowDriverState.itemsOf, gave],
    queued, fun key isDone => by unfold FlowDriverState.isDone at *; rw [done]; exact isDone⟩,
    gave, given, done, opened, ?_, due, asked⟩
  · rw [madeIs, List.map_map]
    exact List.map_congr_left fun a _ => (keeps a).1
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

/-- A call that changes only what neither the `Arrivals` nor what is given depend on, but the flow
calls, in what is neither their path nor how many `Arrivals` each created, and the keys queued and
open, of which it loses none, is quiet. -/
theorem Quiet.same {s t : FlowDriverState} (made : t.arrivalsMade = s.arrivalsMade)
    (arrivalsIds : t.arrivalsIds = s.arrivalsIds) (records : t.arrivalRows = s.arrivalRows)
    (numbers : ∀ path, t.nextNumber path = s.nextNumber path)
    (gave : t.gave = s.gave) (given : t.emittedGiven = s.emittedGiven) (done : t.done = s.done)
    (queued : ∀ key ∈ s.queuedKeys, key ∈ t.queuedKeys) (opened : ∀ key ∈ s.«open», key ∈ t.«open»)
    (due : t.dueGiven = s.dueGiven := by rfl) (asked : t.asksGiven = s.asksGiven := by rfl) : Quiet s t :=
  Quiet.of (made_same made) arrivalsIds records numbers gave given done queued opened due asked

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
    exact Quiet.same rfl rfl rfl (fun _ => rfl) rfl rfl rfl (fun _ mem => List.mem_append_left _ mem)
      (fun _ mem => List.mem_append_left _ mem)

theorem setCall_quiet (s : FlowDriverState) (path : FlowCallPath) (change : FlowCall → FlowCall)
    (keeps : ∀ c, (change c).path = c.path ∧ (change c).arrivals = c.arrivals) : Quiet s (s.setCall path change) :=
  Quiet.same rfl rfl rfl (nextNumber_setCall s path change keeps) rfl rfl rfl (fun _ mem => mem)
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

theorem add_quiet (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) (cancelUnawaited : Bool) :
    Quiet s (s.add call key cancelUnawaited) := by
  have created : Quiet s (s.created call key cancelUnawaited) := by
    unfold FlowDriverState.created
    cases call with
    | none => exact Quiet.refl s
    | some path =>
      dsimp only
      split
      · exact (own_quiet s path key).trans
          (Quiet.same rfl rfl rfl (fun _ => rfl) rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem))
      · exact Quiet.refl s
  exact created.trans (enqueue_quiet _ key)

theorem wait_quiet (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) : Quiet s (s.wait call key).1 := by
  unfold FlowDriverState.wait
  have owned := ownWaited_quiet s call key
  split
  · exact owned
  · have waits : Quiet (s.ownWaited call key) ((s.ownWaited call key).waiting call key) := by
      unfold FlowDriverState.waiting
      cases call <;> exact Quiet.same rfl rfl rfl (fun _ => rfl) rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)
    exact owned.trans (waits.trans (enqueue_quiet _ key))

/-- `followUp` keeps the result and gives nothing. -/
theorem followUp_quiet (replay : List (Key × Nat)) (s : FlowDriverState) (result : FlowResult) :
    Quiet s (followUp replay s result) := by
  unfold FlowDriverState.followUp
  split <;> exact Quiet.same rfl rfl rfl (fun _ => rfl) rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)

/-- `Arrivals` that each are one of `s`, as it was or no longer waiting. -/
theorem unwaitArrivals_kept (made : List Arrivals) (affected : FlowCallPath → Bool) :
    ∃ g : Arrivals → Arrivals, (∀ a, (g a).core = a.core ∧ ((g a).waiting = true → g a = a))
      ∧ unwaitArrivals made affected = made.map g := by
  refine ⟨fun a => if affected a.call then { a with waiting := false } else a, fun a => ?_, rfl⟩
  by_cases its : affected a.call = true
  · simp [its, Arrivals.core]
  · simp [its]

theorem cancelled_quiet (s : FlowDriverState) (call : FlowCallPath) : Quiet s (s.cancelled call) :=
  Quiet.of (unwaitArrivals_kept s.arrivalsMade (· == call)) rfl rfl (fun _ => rfl) rfl rfl
    rfl (fun _ mem => mem) (fun _ mem => mem)

theorem cancelTask_quiet (s : FlowDriverState) (key : Key) : Quiet s (s.cancelTask key) := by
  rcases cancelTask_cases s key with ⟨_, eq⟩ | ⟨_, eq⟩ <;> rw [eq]
  all_goals
    exact Quiet.same rfl rfl rfl (fun _ => rfl) rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)

theorem cancelUnwaited_quiet (s : FlowDriverState) (key : Key) : Quiet s (s.cancelUnwaited key) := by
  rcases cancelUnwaited_cases s key with eq | ⟨_, _, _, eq⟩ | ⟨_, _, _, eq⟩ <;> rw [eq]
  · exact Quiet.refl s
  all_goals
    exact Quiet.same rfl rfl rfl (fun _ => rfl) rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)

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
          running := s.running - 1, readers := closeReadersOf s.readers call,
          arrivalsMade := closeArrivalsOf s.arrivalsMade call } := by
        refine Quiet.of ⟨fun a => if a.call == call && a.state == .«open» then { a with state := .closed, waiting := false }
          else a, fun a => ?_, rfl⟩ rfl rfl (nextNumber_setCall s call _ fun _ => ⟨rfl, rfl⟩) rfl rfl rfl
          (fun _ mem => mem) (fun _ mem => mem)
        by_cases its : (a.call == call && a.state == .«open») = true
        · simp only [its, ↓reduceIte]; simp [Arrivals.core]
        · simp only [its, Bool.false_eq_true, ↓reduceIte]; simp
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
  Quiet.same rfl rfl rfl (fun _ => rfl) rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)

theorem stuck_quiet (s : FlowDriverState) (ready : Bool) : Quiet s (s.closeStuck ready).1 := by
  unfold FlowDriverState.closeStuck
  split
  · exact Quiet.refl s
  · exact Quiet.of (unwaitArrivals_kept s.arrivalsMade _) rfl rfl
      (nextNumber_map (fun c => if c.state == .running then { c with closing := true } else c)
        (fun c => by by_cases its : (c.state == .running) = true <;> simp [its]) rfl) rfl rfl rfl
      (fun _ mem => mem) (fun _ mem => mem)

theorem closeEach_quiet (s : FlowDriverState) (paths : List FlowCallPath) :
    Quiet s (paths.foldl (fun s path => s.endCall path .closed) s) := by
  induction paths generalizing s with
  | nil => exact Quiet.refl s
  | cons path rest ih => exact (endCall_quiet s path .closed).trans (ih _)

theorem endStuck_quiet (s : FlowDriverState) (ready : Bool) : Quiet s (s.endStuck ready) := by
  have cleared : Quiet s { s with stuck := [] } :=
    Quiet.same rfl rfl rfl (fun _ => rfl) rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)
  unfold FlowDriverState.endStuck
  split
  · exact cleared
  · exact cleared.trans (closeEach_quiet _ _)

theorem cancelRest_quiet (s : FlowDriverState) : Quiet s s.cancelRest :=
  Quiet.of (unwaitArrivals_kept s.arrivalsMade fun _ => true) rfl rfl
    (nextNumber_map (fun c => if c.state == .running then { c with closing := true } else c)
      (fun c => by by_cases its : (c.state == .running) = true <;> simp [its]) rfl) rfl rfl rfl
    (fun _ mem => mem) (fun _ mem => mem)

theorem closeRest_quiet (s : FlowDriverState) : Quiet s s.closeRest :=
  closeEach_quiet _ _

theorem keep_quiet (s : FlowDriverState) (key : Key) (what : KeptItem) : Quiet s (s.keep key what) := by
  unfold FlowDriverState.keep
  split
  · exact Quiet.refl s
  · exact Quiet.same rfl rfl rfl (fun _ => rfl) rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)

theorem emitted_quiet (s : FlowDriverState) (key : Key) : Quiet s (s.emitted key) :=
  keep_quiet s key .row

theorem read_quiet (s : FlowDriverState) (call : FlowCallPath) (key : Key) : Quiet s (s.read call key).1 := by
  dsimp only [FlowDriverState.read]
  refine (ownWaited_quiet s (some call) key).trans (Quiet.trans ?_ (enqueue_quiet _ key))
  exact Quiet.same rfl rfl rfl (fun _ => rfl) rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)

theorem nextItem_quiet (s : FlowDriverState) (call : FlowCallPath) (id : Nat) : Quiet s (s.nextItem call id).1 := by
  unfold FlowDriverState.nextItem
  split
  · exact Quiet.refl s
  · split
    · exact Quiet.refl s
    · exact Quiet.same rfl rfl rfl (fun _ => rfl) rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)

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
    rfl rfl (fun _ => rfl) rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)
  by_cases its : (b.id == a.id) = true
  · simp only [its, ↓reduceIte]; simp [Arrivals.core]
  · simp only [its, Bool.false_eq_true, ↓reduceIte]; simp

theorem closeArrivals_quiet (s : FlowDriverState) (id : Nat) : Quiet s (s.closeArrivals id) := by
  rcases closeArrivals_cases s id with eq | ⟨a, _, _, eq⟩ <;> rw [eq]
  · exact Quiet.refl s
  · exact (closedArrivals_quiet s a).trans (letEach_quiet _ _)

theorem takeNext_quiet (s : FlowDriverState) : Quiet s s.takeNext := by
  unfold FlowDriverState.takeNext
  split <;> exact Quiet.same rfl rfl rfl (fun _ => rfl) rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)


/-! ## The calls that give an item keep what the `Arrivals` depend on -/

/-- A call that changes each `Arrivals` only in whether it is open and whether it waits, gives items
after those given, but no row and no question of a task whose result was given, loses no key queued
and no result given, and of what the `Arrivals` depend on nothing else, keeps it. -/
theorem Keeps.of {s t : FlowDriverState}
    (made : ∃ g : Arrivals → Arrivals, (∀ a, (g a).core = a.core) ∧ t.arrivalsMade = s.arrivalsMade.map g)
    (arrivalsIds : t.arrivalsIds = s.arrivalsIds) (records : t.arrivalRows = s.arrivalRows)
    (numbers : ∀ path, t.nextNumber path = s.nextNumber path)
    (gave : s.gave <+: t.gave) (items : ∀ key, ({ key := key } : ArrivalItem) ∈ s.gave → t.itemsOf key = s.itemsOf key)
    (queued : ∀ key ∈ s.queuedKeys, key ∈ t.queuedKeys)
    (done : ∀ key, s.isDone key = true → t.isDone key = true) : Keeps s t := by
  obtain ⟨g, keeps, madeIs⟩ := made
  refine ⟨?_, arrivalsIds, records, numbers, gave, items, queued, done⟩
  rw [madeIs, List.map_map]
  exact List.map_congr_left fun a _ => keeps a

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
  exact Quiet.of ⟨g, keeps, woken⟩ rfl rfl (fun _ => rfl) rfl rfl rfl (fun _ mem => mem)
    (fun _ mem => mem)

/-- A give of a row of a task whose result was not given keeps what the `Arrivals` depend on. -/
theorem giveRow_keeps (s : FlowDriverState) (key : Key) (fresh : ({ key := key } : ArrivalItem) ∉ s.gave) :
    Keeps s (s.giveRow key) := by
  obtain ⟨g, keeps, woken⟩ := wake_kept s key
  refine Keeps.of ⟨g, fun a => (keeps a).1, woken⟩ rfl rfl (fun _ => rfl)
    (List.prefix_append _ _) (fun other mem => ?_) (fun _ mem => mem) (fun _ done => done)
  have differ : other ≠ key := fun same => fresh (same ▸ mem)
  rw [itemsOf_one (s := s) (t := s.giveRow key) (item := { key := key, row := some (s.rowsGiven key) }) rfl rfl other]
  exact ite_eq_right differ

/-- So does a give of a question. -/
theorem giveAsk_keeps (s : FlowDriverState) (key : Key) (fresh : ({ key := key } : ArrivalItem) ∉ s.gave) :
    Keeps s (s.giveAsk key) := by
  obtain ⟨g, keeps, woken⟩ := wake_kept s key
  refine Keeps.of ⟨g, fun a => (keeps a).1, woken⟩ rfl rfl (fun _ => rfl)
    (List.prefix_append _ _) (fun other mem => ?_) (fun _ mem => mem) (fun _ done => done)
  have differ : other ≠ key := fun same => fresh (same ▸ mem)
  rw [itemsOf_one (s := s) (t := s.giveAsk key) (item := askItem key (s.asksGivenOf key)) rfl rfl other]
  exact ite_eq_right differ

theorem giveItem_keeps (s : FlowDriverState) (key : Key) (what : KeptItem)
    (fresh : ({ key := key } : ArrivalItem) ∉ s.gave) : Keeps s (s.giveItem key what) := by
  cases what
  · exact giveRow_keeps s key fresh
  · exact giveAsk_keeps s key fresh

theorem got_keeps (s : FlowDriverState) (result : FlowResult) : Keeps s (s.got result) := by
  unfold FlowDriverState.got
  split
  · apply Quiet.toKeeps
    exact Quiet.same rfl rfl rfl (fun _ => rfl) rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)
  · obtain ⟨g, keeps, woken⟩ := wake_kept s result.key
    refine Keeps.of ⟨g, fun a => (keeps a).1, woken⟩ rfl rfl (fun _ => rfl)
      (List.prefix_append _ _)
      (fun key _ => itemsOf_of_none (more := [{ key := result.key }]) rfl
        (fun item mem => by simp only [List.mem_singleton] at mem; subst mem; exact ⟨rfl, rfl⟩) key)
      (fun _ mem => mem) (fun key done => ?_)
    show (s.done.filter (·.key != result.key) ++ [result]).any (·.key == key) = true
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

/-- The outcomes the run's word gives are no rows and no questions. -/
theorem freshOutcomes_none (s : FlowDriverState) (known : List (Key × Nat)) :
    ∀ item ∈ s.freshOutcomes known, item.row = none ∧ item.ask = none := by
  intro item mem
  obtain ⟨o, _, rfl⟩ := List.mem_map.mp (List.mem_filter.mp mem).1
  exact ⟨rfl, rfl⟩

/-- Nor are deadlines. -/
theorem deadlines_none (ds : List Deadline) : ∀ item ∈ ds.map (·.item), item.row = none ∧ item.ask = none := by
  intro item mem
  obtain ⟨d, _, rfl⟩ := List.mem_map.mp mem
  exact ⟨rfl, rfl⟩

/-- It gives outcomes after the items given, and keeps the rest of what the `Arrivals` depend on. -/
theorem decided_keeps (s : FlowDriverState) (handles : List Nat) (known : List (Key × Nat)) :
    Keeps s (s.decided handles known) := by
  obtain ⟨g, keeps, woken⟩ := decided_woken s handles known
  exact Keeps.of ⟨g, fun a => (keeps a).1, woken⟩ rfl rfl (fun _ => rfl)
    (List.prefix_append _ _) (fun key _ => itemsOf_of_none rfl (freshOutcomes_none s known) key)
    (fun _ mem => mem) (fun _ done => done)

theorem followUp_keeps (replay : List (Key × Nat)) (s : FlowDriverState) (result : FlowResult) :
    Keeps s (followUp replay s result) :=
  (followUp_quiet replay s result).toKeeps

/-- A question the poll finds is kept, and gives nothing. -/
theorem asked_quiet (s : FlowDriverState) (key : Key) : Quiet s (s.asked key).1 :=
  (keep_quiet s key .question).trans (AsksOnly.quiet (asked_only s key))

theorem asked_keeps (s : FlowDriverState) (key : Key) : Keeps s (s.asked key).1 :=
  (asked_quiet s key).toKeeps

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
  exact Keeps.of ⟨g, fun a => (keeps a).1, woken⟩ rfl rfl (fun _ => rfl)
    (List.prefix_append _ _) (fun key _ => itemsOf_of_none rfl (deadlines_none ds) key)
    (fun _ mem => mem) (fun _ done => done)

/-- A deadline flow code makes changes no `Arrivals` and gives nothing. -/
theorem deadline_quiet (s : FlowDriverState) (call : FlowCallPath) (time : Time) (fresh : Bool) :
    Quiet s (s.deadline call time fresh).1 := by
  unfold FlowDriverState.deadline
  split
  · exact Quiet.refl s
  · exact (setCall_quiet s call (fun c => { c with deadlines := c.deadlines + 1 }) fun _ => ⟨rfl, rfl⟩).trans
      (Quiet.same rfl rfl rfl (fun _ => rfl) rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem))

/-- A notice flow code sends changes no `Arrivals` and gives nothing. -/
theorem notify_quiet (s : FlowDriverState) (call : FlowCallPath) (key : Key) : Quiet s (s.notify call key).1 := by
  unfold FlowDriverState.notify
  split
  · exact Quiet.refl s
  · exact setCall_quiet s call _ fun _ => ⟨rfl, rfl⟩

/-! ## What holds of each `Arrivals` -/

/-- What holds of one `Arrivals` `a` in a record the driver reaches. While the driver recorded no
row of it, it gave the record's first items (`inRecord`), and while it follows its record, the
driver recorded none (`following`). Each item it gave was given to the flow code, is of one of its
sources (`results`), and it gave none twice. Of each task, the rows and the questions it gave are the
first of those given to the flow code, in their order (`first`), and those it gave before the
task's result are all of them (`whole`). Its number is below the number of the next `Arrivals` of
its flow call. -/
structure ArrivalAgree (s : FlowDriverState) (a : Arrivals) : Prop where
  inRecord : s.wrote a = false → a.taken <+: a.oracle
  following : a.follows = true → s.wrote a = false
  given : ∀ item ∈ a.taken, item ∈ s.gave
  results : ∀ item ∈ a.taken, item.source ∈ a.sources
  once : a.taken.Nodup
  first : ∀ key, a.taken.filter (ArrivalItem.ofReader key) <+: s.itemsOf key
  whole : ∀ key pre post, a.taken = pre ++ ({ key := key } : ArrivalItem) :: post →
    pre.filter (ArrivalItem.ofReader key) = s.itemsOf key
  number : a.number < s.nextNumber a.call

/-- The `Arrivals` of a record agree: each does (`ArrivalAgree`); their ids are 0, 1, … in the order
flow code created them; no two have one flow call and one number; each row the driver recorded is of
one of them; and what is read of the record of each, from the record it was given and the
rows the driver recorded, is what it gave once the driver recorded a row of it, and its record
before. -/
structure ArrivalsAgree (s : FlowDriverState) : Prop where
  each : ∀ a ∈ s.arrivalsMade, ArrivalAgree s a
  ids : s.arrivalsMade.map (·.id) = List.range s.arrivalsIds
  distinct : s.arrivalsMade.Pairwise fun a b => a.call ≠ b.call ∨ a.number ≠ b.number
  rowsOf : ∀ row ∈ s.arrivalRows, ∃ a ∈ s.arrivalsMade, row.call = a.call.id ∧ row.arrivals = a.number
  record : ∀ a ∈ s.arrivalsMade,
    recordAfter a.oracle s.arrivalRows.reverse a.call.id a.number = if s.wrote a then a.taken else a.oracle

/-- Every item given to the flow code is in `gave`, and only those: a row, once that many rows of its
task were given, and a result, once it was given. -/
def GaveAgree (s : FlowDriverState) : Prop :=
  ∀ item, item ∈ s.gave ↔ s.givenItem item = true

/-- The result of a task is given to the flow code exactly once the driver gave it. -/
theorem GaveAgree.result {s : FlowDriverState} (h : GaveAgree s) (key : Key) :
    ({ key := key } : ArrivalItem) ∈ s.gave ↔ s.isDone key = true := by
  rw [h]; simp [FlowDriverState.givenItem, ArrivalItem.counted]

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

theorem wrote_keeps {s t : FlowDriverState} (keeps : Keeps s t) {a b : Arrivals} (call : a.call = b.call)
    (number : a.number = b.number) : t.wrote a = s.wrote b := by
  simp [FlowDriverState.wrote, keeps.records, call, number]

/-- A call that keeps what the `Arrivals` depend on keeps each agreeing. -/
theorem ArrivalAgree.keeps {s t : FlowDriverState} (keeps : Keeps s t) {a b : Arrivals}
    (h : ArrivalAgree s a) (same : b.core = a.core) : ArrivalAgree t b := by
  obtain ⟨_, call, number, sources, taken, oracle, follows, _⟩ := core_eq same
  have wrote : t.wrote b = s.wrote a := wrote_keeps keeps call number
  refine ⟨fun none => ?_, fun follows' => ?_, fun item mem => ?_, fun item mem => ?_, ?_,
    fun key => ?_, fun key pre post split => ?_, ?_⟩
  · rw [taken, oracle]; exact h.inRecord (wrote ▸ none)
  · rw [wrote]; exact h.following (follows ▸ follows')
  · exact keeps.gave.subset (h.given item (taken ▸ mem))
  · rw [sources]; exact h.results item (taken ▸ mem)
  · rw [taken]; exact h.once
  · rw [taken]; exact (h.first key).trans (keeps.gave.filter (ArrivalItem.ofReader key))
  · rw [taken] at split
    rw [keeps.items key (h.given _ (by rw [split]; exact List.mem_append_right _ List.mem_cons_self))]
    exact h.whole key pre post split
  · rw [keeps.numbers, number, call]; exact h.number

/-- A call that keeps what the `Arrivals` depend on keeps them agreeing. -/
theorem ArrivalsAgree.keeps {s t : FlowDriverState} (keeps : Keeps s t) (h : ArrivalsAgree s) : ArrivalsAgree t := by
  refine ⟨fun b mem => ?_, ?_, ?_, fun row mem => ?_, fun b mem => ?_⟩
  · obtain ⟨a, held, same⟩ := core_mem keeps.cores mem
    exact (h.each a held).keeps keeps same.symm
  · have ids : ∀ (made : List Arrivals), made.map (·.id) = (made.map (·.core)).map (·.1) := fun made => by
      rw [List.map_map]; rfl
    rw [ids, keeps.cores, ← ids, keeps.arrivalsIds]
    exact h.ids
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

/-- A question given keeps the items given agreeing. -/
theorem GaveAgree.giveAsk {s : FlowDriverState} (h : GaveAgree s) (key : Key) : GaveAgree (s.giveAsk key) := by
  refine h.outcomes [askItem key (s.asksGivenOf key)] rfl (fun item mem => ?_) rfl rfl
  simp only [List.mem_singleton] at mem
  subst mem
  rfl

theorem GaveAgree.giveItem {s : FlowDriverState} (h : GaveAgree s) (key : Key) (what : KeptItem) :
    GaveAgree (s.giveItem key what) := by
  cases what
  · exact h.giveRow key
  · exact h.giveAsk key

theorem GaveAgree.asked {s : FlowDriverState} (h : GaveAgree s) (key : Key) : GaveAgree (s.asked key).1 :=
  h.quiet (asked_quiet s key)

/-- A give of deadlines gives deadlines, and keeps the items given agreeing. -/
theorem GaveAgree.due {s : FlowDriverState} (h : GaveAgree s) (ds : List Deadline) (reading : Option Time) :
    GaveAgree (s.due ds reading) := by
  refine h.outcomes (ds.map (·.item)) rfl (fun item mem => ?_) rfl rfl
  obtain ⟨d, _, rfl⟩ := List.mem_map.mp mem
  rfl

theorem GaveAgree.give {s : FlowDriverState} (h : GaveAgree s) : GaveAgree s.give.1 := by
  rcases give_cases s with ⟨key, what, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨result, what, _, _, _, eq⟩ | ⟨result, _, _, _, eq⟩
    <;> rw [eq]
  · exact (h.same (t := { s with kept := rest }) rfl rfl rfl).giveItem key what
  · exact h
  · exact h.giveItem result.key what
  · exact (h.quiet (takeNext_quiet s)).got result

/-- A give keeps what the `Arrivals` depend on, while the items given agree and each row or question
that waits to be given is of a task whose result was not given: what it gives of a task comes before
the task's result. -/
theorem give_keeps (s : FlowDriverState) (gave : GaveAgree s) (kept : ∀ entry ∈ s.kept, s.isDone entry.1 = false) :
    Keeps s s.give.1 := by
  have fresh : ∀ key, s.isDone key = false → ({ key := key } : ArrivalItem) ∉ s.gave := fun key undone mem => by
    rw [(gave.result key).mp mem] at undone; cases undone
  rcases give_cases s with ⟨key, what, rest, keptIs, eq⟩ | ⟨_, _, eq⟩ | ⟨result, what, _, _, owes, eq⟩
      | ⟨result, _, _, _, eq⟩ <;> rw [eq]
  · exact (Quiet.same (s := s) (t := { s with kept := rest }) rfl rfl rfl (fun _ => rfl) rfl rfl rfl
      (fun _ mem => mem) (fun _ mem => mem)).toKeeps.trans
      (giveItem_keeps _ key what (fresh key (kept (key, what) (by rw [keptIs]; exact List.mem_cons_self))))
  · exact Keeps.refl s
  · exact giveItem_keeps s result.key what (fresh result.key (owed_undone owes))
  · exact (takeNext_quiet s).toKeeps.trans (got_keeps _ result)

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
  refine ⟨fun a mem => ?_, ?_, ?_, fun row mem => ?_, fun a mem => ?_⟩
  · rcases List.mem_append.mp mem with old | new
    · have agree := h.each a old
      exact { agree with number := Nat.lt_of_lt_of_le agree.number (grows a.call) }
    · simp only [List.mem_singleton] at new
      subst new
      refine ⟨fun _ => List.nil_prefix, fun _ => wroteNone, nofun, nofun, List.nodup_nil, fun _ => List.nil_prefix,
        (fun _ pre _ split => by cases pre <;> cases split), ?_⟩
      show found.arrivals < (s.openArrivals call oracle marks found.arrivals).nextNumber call
      rw [numbers, ite_eq_left rfl]; omega
  · show (s.arrivalsMade ++ [a₀]).map (·.id) = List.range (s.arrivalsIds + 1)
    rw [List.map_append, h.ids, List.range_succ]
    rfl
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

theorem arrivalsOf_mem {s : FlowDriverState} {id : Nat} {a : Arrivals} (found : s.arrivalsOf id = some a) :
    a ∈ s.arrivalsMade ∧ a.id = id := by
  unfold FlowDriverState.arrivalsOf at found
  exact ⟨List.mem_of_find?_eq_some found, by simpa using List.find?_some found⟩

/-- A source joins an `Arrivals`: what each `Arrivals` gave, its record and its place stay, and its
sources only grow, so the `Arrivals` keep agreeing. -/
theorem ArrivalsAgree.joined {s : FlowDriverState} (h : ArrivalsAgree s) (id : Nat) (source : ArrivalSource) :
    ArrivalsAgree (s.setArrivals id fun b => { b with sources := b.sources ++ [source], waiting := false }) := by
  let g : Arrivals → Arrivals := fun b =>
    if b.id == id then { b with sources := b.sources ++ [source], waiting := false } else b
  have madeIs : (s.setArrivals id fun b => { b with sources := b.sources ++ [source], waiting := false }).arrivalsMade
      = s.arrivalsMade.map g := rfl
  have fields : ∀ b, (g b).id = b.id ∧ (g b).call = b.call ∧ (g b).number = b.number ∧ (g b).taken = b.taken
      ∧ (g b).oracle = b.oracle ∧ (g b).follows = b.follows ∧ (∀ x ∈ b.sources, x ∈ (g b).sources) := by
    intro b
    dsimp only [g]
    split
    · exact ⟨rfl, rfl, rfl, rfl, rfl, rfl, fun x mem => List.mem_append_left _ mem⟩
    · exact ⟨rfl, rfl, rfl, rfl, rfl, rfl, fun x mem => mem⟩
  have wrote : ∀ b, (s.setArrivals id fun b => { b with sources := b.sources ++ [source], waiting := false }).wrote (g b)
      = s.wrote b := fun b => by
    simp only [FlowDriverState.wrote, FlowDriverState.setArrivals, (fields b).2.1, (fields b).2.2.1]
  refine ⟨fun b mem => ?_, ?_, ?_, fun row mem => ?_, fun b mem => ?_⟩
  · rw [madeIs] at mem
    obtain ⟨a, held, rfl⟩ := List.mem_map.mp mem
    have ha := h.each a held
    obtain ⟨_, call, number, taken, oracle, follows, sources⟩ := fields a
    refine ⟨fun none => ?_, fun follows' => ?_, fun item mem => ?_, fun item mem => ?_, ?_,
      fun key => ?_, fun key pre post split => ?_, ?_⟩
    · rw [taken, oracle]; exact ha.inRecord (wrote a ▸ none)
    · rw [wrote]; exact ha.following (follows ▸ follows')
    · exact ha.given item (taken ▸ mem)
    · exact sources _ (ha.results item (taken ▸ mem))
    · rw [taken]; exact ha.once
    · rw [taken]; exact ha.first key
    · rw [taken] at split; exact ha.whole key pre post split
    · rw [call, number]; exact ha.number
  · show (s.arrivalsMade.map g).map (·.id) = List.range s.arrivalsIds
    rw [List.map_map, ← h.ids]
    exact List.map_congr_left fun b _ => (fields b).1
  · rw [madeIs, List.pairwise_map]
    refine List.Pairwise.imp (fun {a b} apart => ?_) h.distinct
    rw [(fields a).2.1, (fields a).2.2.1, (fields b).2.1, (fields b).2.2.1]
    exact apart
  · obtain ⟨a, held, call, number⟩ := h.rowsOf row mem
    refine ⟨g a, by rw [madeIs]; exact List.mem_map_of_mem held, ?_, ?_⟩
    · rw [(fields a).2.1]; exact call
    · rw [(fields a).2.2.1]; exact number
  · rw [madeIs] at mem
    obtain ⟨a, held, rfl⟩ := List.mem_map.mp mem
    obtain ⟨_, call, number, taken, oracle, _, _⟩ := fields a
    rw [call, number, taken, oracle, wrote]
    exact h.record a held

theorem ArrivalsAgree.addSource {s : FlowDriverState} (h : ArrivalsAgree s) (id : Nat) (source : ArrivalSource) :
    ArrivalsAgree (s.addSource id source) := by
  rcases addSource_cases s id source with eq | ⟨a, key, found, _, _, fits, ⟨_, eq⟩ | ⟨_, eq⟩⟩ <;> rw [eq]
  · exact h
  · exact ((h.joined id source).keeps (ownWaited_quiet _ _ key).toKeeps).keeps (enqueue_quiet _ key).toKeeps
  · exact h.joined id source

theorem ArrivalsAgree.addEach {s : FlowDriverState} (h : ArrivalsAgree s) (id : Nat) (sources : List ArrivalSource) :
    ArrivalsAgree (sources.foldl (fun t source => t.addSource id source) s) := by
  induction sources generalizing s with
  | nil => exact h
  | cons source rest ih => exact ih (h.addSource id source)

theorem ArrivalsAgree.arrivals {s : FlowDriverState} (h : ArrivalsAgree s)
    (call : FlowCallPath) (oracle : List ArrivalItem) (marks : List (Option ArrivalMark)) (sources : List ArrivalSource) :
    ArrivalsAgree (s.arrivals call oracle marks sources).1 := by
  rcases arrivals_cases s call oracle marks sources with ⟨eq, _⟩ | ⟨found, is, eq⟩ <;> rw [eq]
  · exact h
  · exact (h.openArrivals is oracle marks).addEach _ _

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

/-- An `Arrivals` that changes in whether it follows its record and whether it waits, so that it
follows its record only if it did, keeps them agreeing. -/
theorem ArrivalsAgree.restate {s : FlowDriverState} (h : ArrivalsAgree s) {a : Arrivals} (held : a ∈ s.arrivalsMade)
    (state : Arrivals → ArrivalsState) (follows waiting : Bool) (only : follows = true → a.follows = true) :
    ArrivalsAgree (s.setArrivals a.id fun b => { b with state := state b, follows := follows, waiting := waiting }) := by
  let change : Arrivals → Arrivals := fun b =>
    if b.id == a.id then { b with state := state b, follows := follows, waiting := waiting } else b
  have madeIs : (s.setArrivals a.id fun b => { b with state := state b, follows := follows, waiting := waiting }).arrivalsMade
      = s.arrivalsMade.map change := rfl
  have cases_ : ∀ b ∈ (s.setArrivals a.id fun b => { b with state := state b, follows := follows, waiting := waiting }).arrivalsMade,
      b = { a with state := state a, follows := follows, waiting := waiting } ∨ b ∈ s.arrivalsMade := by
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
  refine ⟨fun b mem => ?_, ?_, ?_, fun row mem => ?_, fun b mem => ?_⟩
  · rcases cases_ b mem with rfl | old
    · exact { ha with following := fun follows' => ha.following (only follows') }
    · exact { h.each b old with }
  · show (s.arrivalsMade.map change).map (·.id) = List.range s.arrivalsIds
    rw [List.map_map, ← h.ids]
    exact List.map_congr_left fun b _ => (fields b).1
  · rw [madeIs, List.pairwise_map]
    exact h.distinct.imp fun {b c} differ => by rw [(fields b).2.1, (fields c).2.1, (fields b).2.2.1, (fields c).2.2.1]; exact differ
  · obtain ⟨b, held', call, number⟩ := h.rowsOf row mem
    exact ⟨change b, by rw [madeIs]; exact List.mem_map_of_mem held', by rw [call, (fields b).2.1],
      by rw [number, (fields b).2.2.1]⟩
  · rcases cases_ b mem with rfl | old
    · exact h.record a held
    · exact h.record b old

/-- An `Arrivals` that changes in whether it follows its record and whether it waits, so that it
follows its record only if it did, keeps them agreeing. -/
theorem ArrivalsAgree.refollow {s : FlowDriverState} (h : ArrivalsAgree s) {a : Arrivals} (held : a ∈ s.arrivalsMade)
    (follows waiting : Bool) (only : follows = true → a.follows = true) :
    ArrivalsAgree (s.setArrivals a.id fun b => { b with follows := follows, waiting := waiting }) :=
  h.restate held (·.state) follows waiting only

/-- `a` ends, for each of its sources ended: it keeps them agreeing. -/
theorem ArrivalsAgree.endArrivals {s : FlowDriverState} (h : ArrivalsAgree s) {a : Arrivals} (held : a ∈ s.arrivalsMade)
    (_over : a.sources.all (s.sourceOver a) = true) (follows : Bool) (only : follows = true → a.follows = true) :
    ArrivalsAgree (s.endArrivals a follows) :=
  h.restate held (fun _ => .ended) follows false only

/-- A row of the shape the driver gives is counted. -/
theorem counted_of_row {item : ArrivalItem} {n : Nat} (row : item.row = some n) (formed : item.wellFormed = true) :
    item.counted = true := by
  obtain ⟨key, r, notice, q, d⟩ := item
  simp only at row
  subst row
  cases notice <;> cases q <;> cases d <;> simp_all [ArrivalItem.wellFormed, ArrivalItem.counted]

/-- What an item that is the next of a source of `a` is: of the shape the driver gives, of a source
of `a`, and one `a` did not give; of a task, the first of its rows and questions given to the flow code
that `a` did not give, or, once `a` gave each of them, the next row or the next question still to be
given, or another item: its result. -/
theorem offers_cases {s : FlowDriverState} {a : Arrivals} {item : ArrivalItem} (offers : s.offers a item = true) :
    item.wellFormed = true ∧ item.source ∈ a.sources ∧ item ∉ a.taken
      ∧ ∀ key, item.source = .task key →
        (s.itemsOf key)[a.readOf key]? = some item
          ∨ ((s.itemsOf key)[a.readOf key]? = none
            ∧ ((∃ n, item.row = some n ∧ n = s.rowsGiven key)
              ∨ (item.row = none ∧ ∃ n, item.ask = some n ∧ n = s.asksGivenOf key)
              ∨ (item.row = none ∧ item.ask = none))) := by
  unfold FlowDriverState.offers at offers
  simp only [Bool.and_eq_true, Bool.not_eq_true'] at offers
  obtain ⟨⟨⟨formed, source⟩, untaken⟩, next⟩ := offers
  refine ⟨formed, by simpa [List.contains_iff_mem] using source, by simpa using untaken, fun key is => ?_⟩
  rw [is] at next
  dsimp only at next
  cases found : (s.itemsOf key)[a.readOf key]? with
  | some x =>
    rw [found] at next
    exact Or.inl (by rw [beq_iff_eq.mp next])
  | none =>
    rw [found] at next
    refine Or.inr ⟨rfl, ?_⟩
    cases row : item.row with
    | some n => rw [row] at next; exact Or.inl ⟨n, rfl, by simpa using next⟩
    | none =>
      rw [row] at next
      cases ask : item.ask with
      | some n => rw [ask] at next; exact Or.inr (Or.inl ⟨rfl, n, rfl, by simpa using next⟩)
      | none => exact Or.inr (Or.inr ⟨rfl, rfl⟩)

/-- The next item of a source of `a` is one `a` did not give. -/
theorem ArrivalAgree.untaken {s : FlowDriverState} {a : Arrivals} (_ha : ArrivalAgree s a) {item : ArrivalItem}
    (offers : s.offers a item = true) : item ∉ a.taken :=
  (offers_cases offers).2.2.1

/-- The source of an item with no notice and no deadline, a row, a question or a result: its task. -/
theorem source_task {item : ArrivalItem} (notice : item.notice = none) (deadline : item.deadline = none) :
    item.source = .task item.key := by
  unfold ArrivalItem.source; rw [notice, deadline]

/-- A question of the shape the driver gives has no row, no notice and no deadline. -/
theorem ask_fields {item : ArrivalItem} {n : Nat} (formed : item.wellFormed = true) (ask : item.ask = some n) :
    item.row = none ∧ item.notice = none ∧ item.deadline = none := by
  obtain ⟨k, r, nt, q, d⟩ := item
  simp only at ask
  subst ask
  cases nt <;> cases d <;> cases r <;> simp_all [ArrivalItem.wellFormed]

/-- A row of a task is given to the flow code exactly once that many rows of the task were given. -/
theorem GaveAgree.row {s : FlowDriverState} (h : GaveAgree s) (key : Key) (n : Nat) :
    ({ key := key, row := some n } : ArrivalItem) ∈ s.gave ↔ n < s.rowsGiven key := by
  rw [h]; simp [FlowDriverState.givenItem, ArrivalItem.counted]

/-- A question of a task numbered below the count of its questions given was given to the flow code. -/
theorem ReadersAgree.ask_given {s : FlowDriverState} (h : ReadersAgree s) {key : Key} {n : Nat}
    (below : n < s.asksGivenOf key) : askItem key n ∈ s.gave := by
  have listed : askItem key n ∈ (s.itemsOf key).filter (fun item => item.ask.isSome) := by
    rw [h.asks key]; exact List.mem_map.mpr ⟨n, List.mem_range.mpr below, rfl⟩
  exact (List.mem_filter.mp (List.mem_filter.mp listed).1).1

/-- A question given to the flow code is numbered below the count of its task's questions given. -/
theorem ReadersAgree.ask_below {s : FlowDriverState} (h : ReadersAgree s) {item : ArrivalItem} (mem : item ∈ s.gave)
    {n : Nat} (ask : item.ask = some n) : n < s.asksGivenOf item.key := by
  have listed : item ∈ (s.itemsOf item.key).filter (fun item => item.ask.isSome) := by
    refine List.mem_filter.mpr ⟨List.mem_filter.mpr ⟨mem, ?_⟩, by simp [ask]⟩
    simp [ArrivalItem.ofReader, ask]
  rw [h.asks item.key] at listed
  obtain ⟨m, below, is⟩ := List.mem_map.mp listed
  rw [← is] at ask
  simp only [askItem, Option.some.injEq] at ask
  rw [← ask]
  exact List.mem_range.mp below

/-- An item of the shape the driver gives that is no row and no question, whose source is over, was
given by `a`. -/
theorem sourceOver_taken (s : FlowDriverState) (a : Arrivals) {item : ArrivalItem} (row : item.row = none)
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

/-- A row or a question of the shape the driver gives has no notice and no deadline: its task is its
source. -/
theorem reader_fields {item : ArrivalItem} (formed : item.wellFormed = true)
    (reads : (item.row.isSome || item.ask.isSome) = true) : item.notice = none ∧ item.deadline = none := by
  cases row : item.row with
  | some n =>
    obtain ⟨notice, _, deadline⟩ := counted_fields (counted_of_row row formed)
    exact ⟨notice, deadline⟩
  | none =>
    cases ask : item.ask with
    | none => rw [row, ask] at reads; cases reads
    | some n =>
      obtain ⟨_, notice, deadline⟩ := ask_fields formed ask
      exact ⟨notice, deadline⟩

/-- A row or a question of a task given to the flow code is the task's row or question of some
number. -/
theorem ReadersAgree.item_shape {s : FlowDriverState} (h : ReadersAgree s) {key : Key} {x : ArrivalItem}
    (mem : x ∈ s.itemsOf key) : (∃ n, x = { key := key, row := some n }) ∨ ∃ n, x = askItem key n := by
  cases row : x.row with
  | some n =>
    have listed : x ∈ (s.itemsOf key).filter (fun item => item.row.isSome) :=
      List.mem_filter.mpr ⟨mem, by simp [row]⟩
    rw [h.rows key] at listed
    obtain ⟨m, _, is⟩ := List.mem_map.mp listed
    exact Or.inl ⟨m, is.symm⟩
  | none =>
    have ask : x.ask.isSome = true := by
      have reads := (List.mem_filter.mp mem).2
      simp only [ArrivalItem.ofReader, row, Option.isSome_none, Bool.false_or, Bool.and_eq_true] at reads
      exact reads.2
    have listed : x ∈ (s.itemsOf key).filter (fun item => item.ask.isSome) := List.mem_filter.mpr ⟨mem, ask⟩
    rw [h.asks key] at listed
    obtain ⟨m, _, is⟩ := List.mem_map.mp listed
    exact Or.inr ⟨m, is.symm⟩

/-- So it has the shape the driver gives, and its task is its source. -/
theorem ReadersAgree.item_task {s : FlowDriverState} (h : ReadersAgree s) {key : Key} {x : ArrivalItem}
    (mem : x ∈ s.itemsOf key) : x.wellFormed = true ∧ x.source = .task key := by
  rcases h.item_shape mem with ⟨n, rfl⟩ | ⟨n, rfl⟩ <;> exact ⟨rfl, rfl⟩

/-- A list whose members of either answer of `p` are each once in it holds each member once. -/
theorem nodup_of_filter {α : Type} (p : α → Bool) {l : List α} (yes : (l.filter p).Nodup)
    (no : (l.filter fun x => !p x).Nodup) : l.Nodup := by
  induction l with
  | nil => exact List.nodup_nil
  | cons x rest ih =>
    by_cases px : p x = true
    · rw [List.filter_cons_of_pos px, List.nodup_cons] at yes
      rw [List.filter_cons_of_neg (by simp [px])] at no
      exact List.nodup_cons.mpr ⟨fun mem => yes.1 (List.mem_filter.mpr ⟨mem, px⟩), ih yes.2 no⟩
    · rw [List.filter_cons_of_neg px] at yes
      rw [List.filter_cons_of_pos (by simpa using px), List.nodup_cons] at no
      exact List.nodup_cons.mpr ⟨fun mem => no.1 (List.mem_filter.mpr ⟨mem, by simpa using px⟩), ih yes no.2⟩

/-- The values of a function that is one to one, at 0, 1, …, are each once in their list. -/
theorem nodup_range_map {α : Type} {f : Nat → α} (inj : ∀ m n, f m = f n → m = n) (k : Nat) :
    ((List.range k).map f).Nodup :=
  List.pairwise_map.mpr (List.Pairwise.imp (fun differ same => differ (inj _ _ same)) List.nodup_range)

/-- The rows and the questions of a task given to the flow code are each given once. -/
theorem ReadersAgree.items_nodup {s : FlowDriverState} (h : ReadersAgree s) (key : Key) : (s.itemsOf key).Nodup := by
  refine nodup_of_filter (fun item => item.row.isSome) ?_ ?_
  · rw [h.rows key]
    exact nodup_range_map (fun m n same => by simpa using same) _
  · have same : ((s.itemsOf key).filter fun item => !item.row.isSome)
        = (s.itemsOf key).filter fun item => item.ask.isSome :=
      List.filter_congr fun x mem => by rcases h.item_shape mem with ⟨n, rfl⟩ | ⟨n, rfl⟩ <;> rfl
    show ((s.itemsOf key).filter fun item => !item.row.isSome).Nodup
    rw [same, h.asks key]
    exact nodup_range_map (fun m n same => by simpa [askItem] using same) _

/-- Of a task whose result `a` gave, what it gave before the result holds every row and every
question of the task given to the flow code, and what it gave after it none. -/
theorem ArrivalAgree.around {s : FlowDriverState} {a : Arrivals} (ha : ArrivalAgree s a) {key : Key}
    {pre post : List ArrivalItem} (split : a.taken = pre ++ ({ key := key } : ArrivalItem) :: post) :
    pre.filter (ArrivalItem.ofReader key) = s.itemsOf key ∧ post.filter (ArrivalItem.ofReader key) = [] := by
  have before := ha.whole key pre post split
  refine ⟨before, ?_⟩
  have first := (ha.first key).length_le
  rw [split, List.filter_append, List.filter_cons_of_neg (by simp [ArrivalItem.ofReader]), before,
    List.length_append] at first
  exact List.eq_nil_of_length_eq_zero (by omega)

/-- Once `a` gave a task's result, it gave every row and every question of the task given to the flow
code. -/
theorem ArrivalAgree.full {s : FlowDriverState} {a : Arrivals} (ha : ArrivalAgree s a) {key : Key}
    (result : ({ key := key } : ArrivalItem) ∈ a.taken) :
    a.taken.filter (ArrivalItem.ofReader key) = s.itemsOf key := by
  obtain ⟨pre, post, split⟩ := List.append_of_mem result
  obtain ⟨before, after⟩ := ha.around split
  rw [split, List.filter_append, List.filter_cons_of_neg (by simp [ArrivalItem.ofReader]), before, after,
    List.append_nil]

/-- The first of the rows and the questions of a task given to the flow code that `a` did not give is
not one it gave. -/
theorem ArrivalAgree.next_untaken {s : FlowDriverState} {a : Arrivals} (ha : ArrivalAgree s a)
    (readers : ReadersAgree s) {key : Key} {x : ArrivalItem} (next : (s.itemsOf key)[a.readOf key]? = some x) :
    x ∉ a.taken := by
  intro mem
  obtain ⟨rest, whole⟩ := ha.first key
  have nodup := readers.items_nodup key
  rw [← whole] at nodup next
  unfold Arrivals.readOf at next
  rw [List.getElem?_append_right (Nat.le_refl _), Nat.sub_self] at next
  cases rest with
  | nil => cases next
  | cons y tail =>
    simp only [List.getElem?_cons_zero, Option.some.injEq] at next
    subst next
    have reads : ArrivalItem.ofReader key y = true := by
      have inItems : y ∈ s.itemsOf key := by rw [← whole]; exact List.mem_append_right _ List.mem_cons_self
      exact (List.mem_filter.mp inItems).2
    exact (List.nodup_append.mp nodup).2.2 y (List.mem_filter.mpr ⟨mem, reads⟩) y List.mem_cons_self rfl

/-- The first of the rows and the questions of a task given to the flow code that `a` did not give is
the next item of the task, when the task is a source of `a`. -/
theorem offers_next {s : FlowDriverState} {a : Arrivals} {key : Key} {x : ArrivalItem}
    (formed : x.wellFormed = true) (source : x.source = .task key) (has : ArrivalSource.task key ∈ a.sources)
    (untaken : x ∉ a.taken) (next : (s.itemsOf key)[a.readOf key]? = some x) : s.offers a x = true := by
  unfold FlowDriverState.offers
  rw [source]
  dsimp only
  rw [next]
  simp [formed, has, untaken]

/-- Once `a` gave every row and every question of a task given to the flow code, the task's result is
its next item, when the task is a source of `a` and `a` did not give the result. -/
theorem offers_result {s : FlowDriverState} {a : Arrivals} {key : Key} (has : ArrivalSource.task key ∈ a.sources)
    (untaken : ({ key := key } : ArrivalItem) ∉ a.taken) (past : (s.itemsOf key)[a.readOf key]? = none) :
    s.offers a { key := key } = true := by
  unfold FlowDriverState.offers
  have source : ({ key := key } : ArrivalItem).source = .task key := rfl
  rw [source]
  dsimp only
  rw [past]
  simp [ArrivalItem.wellFormed, has, untaken]

/-- The next item of a source of `a` whose source is over was not given to the flow code: it is a
row or a question of a task whose result was given. -/
theorem ArrivalAgree.over_ungiven {s : FlowDriverState} {a : Arrivals} (ha : ArrivalAgree s a) (gave : GaveAgree s)
    (readers : ReadersAgree s) {item : ArrivalItem} (offers : s.offers a item = true)
    (over : s.sourceOver a item.source = true) :
    item ∉ s.gave ∧ item.notice = none ∧ item.deadline = none ∧ s.isDone item.key = true := by
  obtain ⟨formed, _, untaken, next⟩ := offers_cases offers
  by_cases reads : item.row = none ∧ item.ask = none
  · exact absurd (sourceOver_taken s a reads.1 formed reads.2 over) untaken
  · have task := reader_fields formed (by
      by_cases row : item.row = none
      · have ask : item.ask ≠ none := fun ask => reads ⟨row, ask⟩
        rw [row]
        cases q : item.ask with
        | none => exact absurd q ask
        | some _ => rfl
      · cases r : item.row with
        | none => exact absurd r row
        | some _ => rfl)
    have source := source_task task.1 task.2
    rw [source] at over
    have result : ({ key := item.key } : ArrivalItem) ∈ a.taken := by
      simpa [FlowDriverState.sourceOver, List.contains_iff_mem] using over
    have past : (s.itemsOf item.key)[a.readOf item.key]? = none :=
      List.getElem?_eq_none (Nat.le_of_eq (by unfold Arrivals.readOf; rw [ha.full result]))
    refine ⟨fun mem => ?_, task.1, task.2, (gave.result _).mp (ha.given _ result)⟩
    rcases next item.key source with found | ⟨_, ⟨n, row, at_⟩ | ⟨_, n, ask, at_⟩ | both⟩
    · rw [past] at found; cases found
    · have given := (gave item).mp mem
      rw [givenItem_counted s (counted_of_row row formed), row] at given
      simp only [decide_eq_true_eq] at given
      omega
    · have below := readers.ask_below mem ask
      omega
    · exact reads both

/-- While no item given is the next of a source of `a`, a task that is a source of `a` is over
exactly once its result was given. -/
theorem ArrivalAgree.over_iff_done {s : FlowDriverState} {a : Arrivals} (ha : ArrivalAgree s a) (gave : GaveAgree s)
    (readers : ReadersAgree s) (none : ∀ x ∈ s.gave, s.offers a x = false) {key : Key}
    (source : ArrivalSource.task key ∈ a.sources) : s.sourceOver a (.task key) = s.isDone key := by
  cases done : s.isDone key
  · cases c : a.taken.contains { key := key }
    · exact c
    · have mem : ({ key := key } : ArrivalItem) ∈ a.taken := by simpa using c
      have := (gave.result key).mp (ha.given _ mem)
      rw [done] at this; cases this
  · cases c : a.taken.contains { key := key }
    · exfalso
      have untaken : ({ key := key } : ArrivalItem) ∉ a.taken := by simpa using c
      cases next : (s.itemsOf key)[a.readOf key]? with
      | none =>
        have unoffered := none _ ((gave.result key).mpr done)
        rw [offers_result source untaken next] at unoffered
        cases unoffered
      | some x =>
        have inItems : x ∈ s.itemsOf key := List.mem_of_getElem? next
        obtain ⟨formed, xSource⟩ := readers.item_task inItems
        have unoffered := none x (List.mem_filter.mp inItems).1
        rw [offers_next formed xSource source (ha.next_untaken readers next) next] at unoffered
        cases unoffered
    · exact c

/-- The source of an outcome: the outcome of its notice. -/
theorem source_outcome {item : ArrivalItem} {place : Nat} (is : item.notice = some place) :
    item.source = .outcome item.key place := by
  unfold ArrivalItem.source; rw [is]

/-- `a` gives the next item of one of its sources, given to the flow code: at its place in the
record, while it follows the record, or else in the order its items arrived, which the driver
records. This keeps them agreeing. -/
theorem ArrivalsAgree.takeItem {s : FlowDriverState} (h : ArrivalsAgree s) {a : Arrivals} (held : a ∈ s.arrivalsMade)
    {item : ArrivalItem} (offers : s.offers a item = true) (given : item ∈ s.gave)
    (env : ArrivalsEnv) (follows : Bool) (only : follows = true → a.follows = true ∧ a.oracle[a.taken.length]? = some item) :
    ArrivalsAgree (s.takeItem env a item follows) := by
  have ha := h.each a held
  let t := s.takeItem env a item follows
  let change : Arrivals → Arrivals := fun b =>
    if b.id == a.id then { b with taken := b.taken ++ [item], follows := follows, waiting := false } else b
  let a' : Arrivals := { a with taken := a.taken ++ [item], follows := follows, waiting := false }
  let newRow : ArrivalRow :=
    { call := a.call.id, arrivals := a.number, place := a.taken.length, item := item, mark := env.markOf item }
  have madeIs : t.arrivalsMade = s.arrivalsMade.map change := rfl
  have recordsIs : t.arrivalRows = if follows then s.arrivalRows else newRow :: s.arrivalRows := rfl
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
  obtain ⟨formed, source, untaken, next⟩ := offers_cases offers
  /- Once `a` gave every row and question of a task given to the flow code, it gave all of them. -/
  have all : ∀ key, (s.itemsOf key)[a.readOf key]? = none →
      a.taken.filter (ArrivalItem.ofReader key) = s.itemsOf key := fun key past =>
    (ha.first key).eq_of_length (Nat.le_antisymm (ha.first key).length_le
      (by have long := List.getElem?_eq_none_iff.mp past; unfold Arrivals.readOf at long; exact long))
  /- A row or a question is the first of those of its task given to the flow code that `a` did not
  give: it is one of them, and `a` did not give it. -/
  have nextOf : ∀ key, ArrivalItem.ofReader key item = true →
      (s.itemsOf key)[(a.taken.filter (ArrivalItem.ofReader key)).length]? = some item := by
    intro key reads
    simp only [ArrivalItem.ofReader, Bool.and_eq_true, beq_iff_eq] at reads
    have fields := reader_fields formed reads.2
    rcases next key (by rw [source_task fields.1 fields.2, reads.1]) with found | ⟨past, _⟩
    · exact found
    · have inItems : item ∈ s.itemsOf key :=
        List.mem_filter.mpr ⟨given, by simp only [ArrivalItem.ofReader, Bool.and_eq_true, beq_iff_eq]; exact reads⟩
      rw [← all key past] at inItems
      exact absurd (List.mem_filter.mp inItems).1 untaken
  /- The `Arrivals` that gave the item agrees. -/
  have agreeA : ArrivalAgree t a' := by
    refine ⟨fun none => ?_, fun follows' => ?_, fun x mem => ?_, fun x mem => ?_, ?_, fun key => ?_,
      fun key pre post split => ?_, ha.number⟩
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
      · exact ha.results x old
      · simp only [List.mem_singleton] at new; subst new; exact source
    · refine List.nodup_append.mpr ⟨ha.once, by simp, fun x mem y new same => ?_⟩
      simp only [List.mem_singleton] at new
      subst new
      subst same
      exact untaken mem
    · show (a.taken ++ [item]).filter (ArrivalItem.ofReader key) <+: s.itemsOf key
      rw [List.filter_append]
      by_cases reads : ArrivalItem.ofReader key item = true
      · rw [List.filter_cons_of_pos reads, List.filter_nil]
        exact prefix_snoc (ha.first key) (nextOf key reads)
      · rw [List.filter_cons_of_neg reads, List.filter_nil, List.append_nil]
        exact ha.first key
    · change a.taken ++ [item] = pre ++ ({ key := key } : ArrivalItem) :: post at split
      show pre.filter (ArrivalItem.ofReader key) = s.itemsOf key
      rcases List.eq_nil_or_concat post with rfl | ⟨post', last, rfl⟩
      · obtain ⟨takenIs, itemIs⟩ := List.append_inj' split rfl
        have isResult : item = { key := key } := (List.cons.inj itemIs).1
        subst takenIs
        rcases next key (by rw [isResult]; rfl) with found | ⟨past, _⟩
        · have reads := (List.mem_filter.mp (List.mem_of_getElem? found)).2
          rw [isResult] at reads
          simp [ArrivalItem.ofReader] at reads
        · exact all key past
      · have split' : a.taken ++ [item] = (pre ++ ({ key := key } : ArrivalItem) :: post') ++ [last] := by
          rw [split]; simp
        exact ha.whole key pre post' (List.append_inj' split' rfl).1
  /- Every other `Arrivals` agrees as it did. -/
  have agreeOther : ∀ b ∈ s.arrivalsMade, b.id ≠ a.id → ArrivalAgree t b := by
    intro b mb differ
    have hb := h.each b mb
    exact ⟨fun none => hb.inRecord (by rw [← wroteOther b mb differ]; exact none),
      fun follows' => by rw [wroteOther b mb differ]; exact hb.following follows', hb.given, hb.results, hb.once,
      hb.first, hb.whole, hb.number⟩
  refine ⟨fun b mem => ?_, ?_, ?_, fun row mem => ?_, fun b mem => ?_⟩
  · rcases cases_ b mem with rfl | ⟨old, differ⟩
    · exact agreeA
    · exact agreeOther b old differ
  · show (s.arrivalsMade.map change).map (·.id) = List.range s.arrivalsIds
    rw [List.map_map, ← h.ids]
    exact List.map_congr_left fun b _ => (fields b).1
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
    (env : ArrivalsEnv) (call : FlowCallPath) (id : Nat) :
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
    exact h.takeItem held offers ((gave item).mpr givenItem) env true fun _ => ⟨follows, at_⟩
  · obtain ⟨held, _⟩ := arrivalsOf_mem found
    rw [eq]
    rcases liveNext_cases s env a follows with ⟨item, find, eq'⟩ | ⟨_, over, eq'⟩ | ⟨_, _, eq'⟩ <;> rw [eq']
    · have given : item ∈ s.gave := List.mem_of_find?_eq_some find
      exact h.takeItem held (List.find?_some find) given env false nofun
    · exact h.endArrivals held over follows fun yes => (onlyTrue yes).1
    · exact h.refollow held follows true fun yes => (onlyTrue yes).1
  · obtain ⟨held, _⟩ := arrivalsOf_mem found
    obtain ⟨_, _, _, _, _, _, eq⟩ := waits
    rw [eq, setArrivals_waits h found]
    exact h.refollow held a.follows true fun yes => yes

theorem GaveAgree.nextArrival {s : FlowDriverState} (h : GaveAgree s) (env : ArrivalsEnv) (call : FlowCallPath)
    (id : Nat) : GaveAgree (s.nextArrival env call id).1 := by
  obtain ⟨_, _, eq⟩ := nextArrival_advanced s env call id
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
    exact Quiet.same rfl rfl rfl (nextNumber_append _ rfl rfl) rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)
  | some up =>
    exact (setCall_quiet s up (fun call => { call with children := ((s.callOf up).map (·.children)).getD 0 + 1 })
      fun _ => ⟨rfl, rfl⟩).trans
      (Quiet.same rfl rfl rfl (nextNumber_append _ rfl rfl) rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem))


/-! ## An `Arrivals` waits only for a task that may still give an item -/

/-- The task of each task source of an `Arrivals` was given to the queue, or its result was given. -/
def ResultsQueued (s : FlowDriverState) : Prop :=
  ∀ a ∈ s.arrivalsMade, ∀ key, ArrivalSource.task key ∈ a.sources → key ∈ s.queuedKeys ∨ s.isDone key = true

/-- What an `Arrivals` that waits waits on: a task source whose task is open, given to the queue with
no result given; the outcome of a notice, one of its sources, that the driver did not give; or a
deadline, one of its sources, that the driver did not give. -/
def WaitsOn (s : FlowDriverState) (a : Arrivals) : Prop :=
  (∃ key ∈ s.«open», s.sourceOf a key = true)
    ∨ (∃ key place, ArrivalSource.outcome key place ∈ a.sources ∧ outcomeItem key place ∉ s.gave)
    ∨ ∃ call number, ArrivalSource.deadline call number ∈ a.sources ∧ deadlineItem call number ∉ s.gave

/-- Every `Arrivals` that waits is open and waits on something that may still give it an item
(`WaitsOn`). -/
def WaitsOpen (s : FlowDriverState) : Prop :=
  ∀ a ∈ s.arrivalsMade, a.waiting = true → a.state = .«open» ∧ s.WaitsOn a

/-- Whether a task is a source of an `Arrivals` depends on its sources alone. -/
theorem sourceOf_same {s t : FlowDriverState} {a b : Arrivals} (sources : b.sources = a.sources) (key : Key) :
    t.sourceOf b key = s.sourceOf a key := by
  simp [FlowDriverState.sourceOf, sources]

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

/-- What an `Arrivals` waits on stays so in a record that keeps its sources, the keys open, and every
outcome and every deadline not given. -/
theorem WaitsOn.kept {s t : FlowDriverState} {a b : Arrivals} (sources : b.sources = a.sources)
    (opened : ∀ key ∈ s.«open», key ∈ t.«open»)
    (ungiven : ∀ item, Untasked item → item ∉ s.gave → item ∉ t.gave) (h : s.WaitsOn a) :
    t.WaitsOn b := by
  rcases h with ⟨key, keyOpen, has⟩ | ⟨key, place, source, fresh⟩ | ⟨call, number, source, fresh⟩
  · exact .inl ⟨key, opened key keyOpen, (sourceOf_same sources key).trans has⟩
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
  exact ⟨opened, on.kept rfl quiet.opened (fun _ _ fresh => quiet.sameGave ▸ fresh)⟩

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
  exact ⟨opened, WaitsOn.kept (s := s) rfl (fun _ mem => mem) (ungiven_snoc rfl rfl) on⟩

theorem WaitsOpen.giveAsk {s : FlowDriverState} (h : WaitsOpen s) (key : Key) : WaitsOpen (s.giveAsk key) := by
  intro b mem waits
  obtain ⟨held, _⟩ := wake_calm s key mem waits
  obtain ⟨opened, on⟩ := h b held waits
  exact ⟨opened, WaitsOn.kept (s := s) rfl (fun _ mem => mem) (ungiven_snoc rfl rfl) on⟩

theorem WaitsOpen.giveItem {s : FlowDriverState} (h : WaitsOpen s) (key : Key) (what : KeptItem) :
    WaitsOpen (s.giveItem key what) := by
  cases what
  · exact h.giveRow key
  · exact h.giveAsk key

theorem WaitsOpen.got {s : FlowDriverState} (h : WaitsOpen s) (result : FlowResult) : WaitsOpen (s.got result) := by
  unfold FlowDriverState.got
  split
  · intro b mem waits
    obtain ⟨opened, on⟩ := h b mem waits
    exact ⟨opened, on.kept rfl (fun _ mem => mem) (fun _ _ fresh => fresh)⟩
  · intro b mem waits
    obtain ⟨held, unwoken⟩ := wake_calm s result.key mem waits
    obtain ⟨opened, on⟩ := h b held waits
    refine ⟨opened, ?_⟩
    rcases on with ⟨other, otherOpen, has⟩ | ⟨k, p, source, fresh⟩ | ⟨c, n, source, fresh⟩
    · have differ : other ≠ result.key := fun same => by rw [same, unwoken] at has; cases has
      exact .inl ⟨other, List.mem_filter.mpr ⟨otherOpen, by simpa using differ⟩, (sourceOf_same rfl other).trans has⟩
    · exact .inr (.inl ⟨k, p, source, ungiven_snoc (item := { key := result.key }) rfl rfl _ (.inl rfl) fresh⟩)
    · exact .inr (.inr ⟨c, n, source, ungiven_snoc (item := { key := result.key }) rfl rfl _ (.inr rfl) fresh⟩)

theorem WaitsOpen.give {s : FlowDriverState} (h : WaitsOpen s) : WaitsOpen s.give.1 := by
  rcases give_cases s with ⟨key, what, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨result, what, _, _, _, eq⟩ | ⟨result, _, _, _, eq⟩
    <;> rw [eq]
  · exact (h.quiet (Quiet.same (s := s) (t := { s with kept := rest }) rfl rfl rfl (fun _ => rfl) rfl rfl rfl
      (fun _ mem => mem) (fun _ mem => mem))).giveItem key what
  · exact h
  · exact h.giveItem result.key what
  · exact (h.quiet (takeNext_quiet s)).got result

theorem ResultsQueued.addSource {s : FlowDriverState} (h : ResultsQueued s) (id : Nat) (source : ArrivalSource) :
    ResultsQueued (s.addSource id source) := by
  rcases addSource_cases s id source with eq | ⟨a, key, _, keyed, _, _, ⟨_, eq⟩ | ⟨task, eq⟩⟩ <;> rw [eq]
  · exact h
  · let u := s.setArrivals id fun b => { b with sources := b.sources ++ [source], waiting := false }
    have owned := ownWaited_quiet u (some a.call) key
    have queued := enqueue_tame (u.ownWaited (some a.call) key) key
    have madeIs : ((u.ownWaited (some a.call) key).enqueue key).arrivalsMade = u.arrivalsMade := by
      rcases enqueue_cases (u.ownWaited (some a.call) key) key with ⟨eq', _⟩ | ⟨_, _, _, eq'⟩ | ⟨_, _, _, eq'⟩ <;> rw [eq']
      all_goals
        unfold FlowDriverState.ownWaited
        dsimp only
        split <;> rfl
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
    intro b mem k src
    rw [madeIs] at mem
    obtain ⟨b₀, held, rfl⟩ := List.mem_map.mp mem
    by_cases its : (b₀.id == id) = true
    · rw [ite_eq_left its] at src
      rcases List.mem_append.mp src with old | new
      · exact later k (h b₀ held k old)
      · simp only [List.mem_singleton] at new
        subst new
        simp only [FlowDriverState.sourceKey, Option.some.injEq] at keyed
        subst keyed
        exact queued.2
    · rw [ite_eq_right its] at src
      exact later k (h b₀ held k src)
  · intro b mem k src
    obtain ⟨b₀, held, rfl⟩ := List.mem_map.mp mem
    by_cases its : (b₀.id == id) = true
    · rw [ite_eq_left its] at src
      rcases List.mem_append.mp src with old | new
      · exact h b₀ held k old
      · simp only [List.mem_singleton] at new
        subst new
        cases task
    · rw [ite_eq_right its] at src
      exact h b₀ held k src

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

theorem WaitsOpen.asked {s : FlowDriverState} (h : WaitsOpen s) (key : Key) : WaitsOpen (s.asked key).1 :=
  h.quiet (asked_quiet s key)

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
    · simp only [List.mem_singleton] at new; subst new; simp at src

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
follows its record, whether it is open, and whether it waits; and nothing else changes but the rows
the driver records. -/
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
  obtain ⟨_, _, eq⟩ := nextArrival_advanced s env call id
  exact h.mapped g (fun b => (keeps b).1) madeIs (by rw [eq]) (by rw [eq])


/-- A key queued whose result was not given is open. -/
theorem open_of_queued {s : FlowDriverState} (keys : KeysOnce s) {key : Key} (known : key ∈ s.queuedKeys ∨ s.isDone key = true)
    (undone : s.isDone key = false) : key ∈ s.«open» := by
  rw [keys.opened, List.mem_filter]
  rcases known with queued | done
  · exact ⟨queued, by simp [undone]⟩
  · rw [undone] at done; cases done

/-- An `Arrivals` that waits for the next item of one of its sources, not available from the record
and not lost to it, waits for a task that is open, when the item is a row, a question or a result: a
row the run carried that was not given, or any other item of a task that did not start in the current
invocation; and for an outcome or a deadline that was not given, when it is one. -/
theorem record_waits_open {s : FlowDriverState} (keys : KeysOnce s) (results : ResultsQueued s)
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
  obtain ⟨formed, source, _⟩ := offers_cases offers
  have ungivenOf : (item.notice.isSome || item.deadline.isSome) = true → item ∉ s.gave := by
    intro point mem
    unfold FlowDriverState.lost at unlost
    rw [ite_eq_left point, unrecorded] at unlost
    simp only [Bool.not_false, Bool.and_true] at unlost
    have uncounted : item.counted = false := by
      unfold ArrivalItem.counted
      cases hn : item.notice <;> cases hd : item.deadline <;> simp_all
    have given : s.givenItem item = true := by
      rw [givenItem_uncounted s uncounted]
      simpa using mem
    rw [given] at unlost; cases unlost
  obtain ⟨k, r, nt, q, d⟩ := item
  cases nt with
  | some p =>
    have shape : r = none ∧ q = none ∧ d = none := by
      cases q <;> cases d <;> cases r <;> simp_all [ArrivalItem.wellFormed]
    obtain ⟨rfl, rfl, rfl⟩ := shape
    exact Or.inr (Or.inl ⟨p, rfl, source, ungivenOf rfl⟩)
  | none =>
    cases d with
    | some d =>
      have shape : r = none ∧ q = none ∧ k = "" := by
        cases q <;> cases r <;> simp_all [ArrivalItem.wellFormed]
      obtain ⟨rfl, rfl, rfl⟩ := shape
      exact Or.inr (Or.inr ⟨d.1, d.2, rfl, source, ungivenOf rfl⟩)
    | none =>
      unfold FlowDriverState.lost at unlost
      simp only [Option.isSome_none, Bool.or_self, Bool.false_eq_true, ↓reduceIte, unrecorded, Bool.not_false,
        Bool.and_true] at unlost
      have started : s.isDone k = false
          ∧ (env.carriedRow { key := k, row := r, ask := q } = false → s.startedKeys.contains k = false)
          ∧ (env.carriedRow { key := k, row := r, ask := q } = true → s.givenItem { key := k, row := r, ask := q } = false) := by
        by_cases carried : env.carriedRow { key := k, row := r, ask := q } = true
        · simp only [carried, ↓reduceIte, Bool.or_eq_false_iff] at unlost
          exact ⟨unlost.2, fun no => absurd carried (by rw [no]; decide), fun _ => unlost.1⟩
        · simp only [carried, Bool.false_eq_true, ↓reduceIte, Bool.or_eq_false_iff] at unlost
          exact ⟨unlost.2, fun _ => unlost.1, fun yes => absurd yes carried⟩
      have source' : ArrivalSource.task k ∈ a.sources := source
      exact Or.inl ⟨rfl, started.1, started.2.1, started.2.2, open_of_queued keys (results a held k source') started.1,
        by simp [FlowDriverState.sourceOf, source']⟩

/-- An `Arrivals` that waits for its next item in the order its items arrive, for none was given
that is the next of one of its sources and not every source ended, waits on a source that may still
give it one: a task whose result was not given, or an outcome or a deadline that was not given. -/
theorem live_waits_open {s : FlowDriverState} (keys : KeysOnce s) (gave : GaveAgree s) (readers : ReadersAgree s)
    (results : ResultsQueued s) {a : Arrivals} (held : a ∈ s.arrivalsMade) (ha : ArrivalAgree s a)
    (none : s.gave.find? (s.offers a) = none) (notOver : a.sources.all (s.sourceOver a) = false) : s.WaitsOn a := by
  have unoffered : ∀ x ∈ s.gave, s.offers a x = false := fun x mem => by
    simpa using List.find?_eq_none.mp none x mem
  obtain ⟨source, mem, notOver⟩ := List.all_eq_false.mp notOver
  cases source with
  | task key =>
    have undone : s.sourceOver a (.task key) = false := by simpa using notOver
    rw [ha.over_iff_done gave readers unoffered mem] at undone
    exact .inl ⟨key, open_of_queued keys (results a held key mem) undone, by simp [FlowDriverState.sourceOf, mem]⟩
  | outcome key place =>
    simp only [FlowDriverState.sourceOver] at notOver
    have untaken : outcomeItem key place ∉ a.taken := by simpa [List.contains_iff_mem] using notOver
    refine .inr (.inl ⟨key, place, mem, fun given => ?_⟩)
    have offered := unoffered _ given
    have offers : s.offers a (outcomeItem key place) = true := by
      simp only [outcomeItem] at untaken ⊢
      simp [FlowDriverState.offers, ArrivalItem.wellFormed, ArrivalItem.source, mem, untaken]
    rw [offered] at offers; cases offers
  | deadline call number =>
    simp only [FlowDriverState.sourceOver] at notOver
    have untaken : deadlineItem call number ∉ a.taken := by simpa [List.contains_iff_mem] using notOver
    refine .inr (.inr ⟨call, number, mem, fun given => ?_⟩)
    have offered := unoffered _ given
    have offers : s.offers a (deadlineItem call number) = true := by
      simp only [deadlineItem] at untaken ⊢
      simp [FlowDriverState.offers, ArrivalItem.wellFormed, ArrivalItem.source, mem, untaken]
    rw [offered] at offers; cases offers

/-- A read of an `Arrivals` that waits, waits for an open task. -/
theorem WaitsOpen.nextArrival {s : FlowDriverState} (h : WaitsOpen s) (agree : ArrivalsAgree s) (keys : KeysOnce s)
    (gave : GaveAgree s) (readers : ReadersAgree s) (results : ResultsQueued s) (env : ArrivalsEnv)
    (call : FlowCallPath) (id : Nat) : WaitsOpen (s.nextArrival env call id).1 := by
  obtain ⟨_, _, eq⟩ := nextArrival_advanced s env call id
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
      exact ⟨state, on.kept (keeps b₀).1 (fun key mem => opened ▸ mem) (fun _ _ fresh => sameGave ▸ fresh)⟩
    · rw [same] at waits ⊢
      obtain ⟨state, on⟩ := h b₀ held₀ waits
      exact ⟨state, on.kept rfl (fun key mem => opened ▸ mem) (fun _ _ fresh => sameGave ▸ fresh)⟩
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
        exact ⟨opened', live_waits_open keys gave readers results held (agree.each a held) none notOver⟩
  · have held := (arrivalsOf_mem found).1
    have isId := (arrivalsOf_mem found).2
    refine step a (fun b => if b.id == id then { b with waiting := true } else b) (fun b => ?_) (by rw [is]; rfl)
      (fun _ _ => ?_) held
    · split
      · rename_i its; exact ⟨rfl, rfl, fun _ => Or.inl ((beq_iff_eq.mp its).trans isId.symm)⟩
      · exact ⟨rfl, rfl, fun _ => Or.inr rfl⟩
    · simp only [isId, beq_self_eq_true, ↓reduceIte]
      rcases record_waits_open keys results held offers unrecorded unlost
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

/-- A give of deadlines keeps them holding. -/
theorem ArrivalsHold.due {s : FlowDriverState} (h : ArrivalsHold s) (ds : List Deadline) (reading : Option Time) :
    ArrivalsHold (s.due ds reading) :=
  ⟨h.agree.keeps (due_keeps s ds reading), h.gave.due ds reading, h.results.keeps (due_keeps s ds reading),
    h.waits.due ds reading⟩

theorem Reachable.arrivalsHold {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    ArrivalsHold s := by
  induction h with
  | start =>
    refine ⟨⟨nofun, rfl, List.Pairwise.nil, nofun, nofun⟩, fun item => ?_, nofun, nofun⟩
    simp only [List.not_mem_nil, false_iff, Bool.not_eq_true]
    unfold FlowDriverState.givenItem
    split
    · split <;> simp [FlowDriverState.rowsGiven, FlowDriverState.isDone]
    · simp
  | createTop _ ih => exact ih.quiet (create_quiet _ none)
  | create up _ _ ih => exact ih.quiet (create_quiet _ _)
  | add call key cancelUnawaited _ ih => exact ih.quiet (add_quiet _ call key cancelUnawaited)
  | wait call key _ ih => exact ih.quiet (wait_quiet _ call key)
  | followUp result _ ih => exact ih.quiet (followUp_quiet replay _ result)
  | give reached ih =>
    have keeps := give_keeps _ ih.gave reached.kept_not_done
    exact ⟨ih.agree.keeps keeps, ih.gave.give, ih.results.keeps keeps, ih.waits.give⟩
  | cancelled call _ ih => exact ih.quiet (cancelled_quiet _ call)
  | ended call how _ ih => exact ih.quiet (ended_quiet _ call how)
  | attach _ ih => exact ih.quiet (attach_quiet _)
  | closeStuck ready _ ih => exact ih.quiet (stuck_quiet _ ready)
  | endStuck ready _ ih => exact ih.quiet (endStuck_quiet _ ready)
  | cancelRest _ ih => exact ih.quiet (cancelRest_quiet _)
  | closeRest _ ih => exact ih.quiet (closeRest_quiet _)
  | emitted key _ ih => exact ih.quiet (emitted_quiet _ key)
  | read call key _ ih => exact ih.quiet (read_quiet _ call key)
  | nextItem call id _ ih => exact ih.quiet (nextItem_quiet _ call id)
  | arrivals call oracle marks sources _ ih =>
    exact ⟨ih.agree.arrivals call oracle marks sources, ih.gave.arrivals call oracle marks sources,
      ih.results.arrivals call oracle marks sources, ih.waits.arrivals call oracle marks sources⟩
  | addSource id source _ ih =>
    exact ⟨ih.agree.addSource id source, ih.gave.addSource id source, ih.results.addSource id source,
      ih.waits.addSource id source⟩
  | nextArrival env call id reached ih =>
    exact ⟨ih.agree.nextArrival ih.gave env call id, ih.gave.nextArrival env call id,
      ih.results.nextArrival env call id,
      ih.waits.nextArrival ih.agree reached.keys ih.gave reached.readersAgree ih.results env call id⟩
  | closeArrivals id _ ih => exact ih.quiet (closeArrivals_quiet _ id)
  | started key _ ih => exact ih.quiet (started_quiet _ key)
  | asked key _ ih => exact ih.quiet (asked_quiet _ key)
  | answer key number _ ih => exact ih.quiet (AsksOnly.quiet (answer_only _ key number))
  | notify call key _ ih => exact ih.quiet (notify_quiet _ call key)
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

/-- Every item an `Arrivals` gave was given to the flow code, and is of one of its sources
(`ArrivalItem.source`): a row, a question or the result of a task it has as a source, or an outcome or
a deadline it has as a source. -/
theorem Reachable.taken_given {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    ∀ a ∈ s.arrivalsMade, ∀ item ∈ a.taken, item ∈ s.gave ∧ item.source ∈ a.sources := fun a mem item taken =>
  ⟨(h.arrivalsHold.agree.each a mem).given item taken, (h.arrivalsHold.agree.each a mem).results item taken⟩

/-- No `Arrivals` gave one item twice. -/
theorem Reachable.taken_once {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    ∀ a ∈ s.arrivalsMade, a.taken.Nodup := fun a mem => (h.arrivalsHold.agree.each a mem).once

/-- An `Arrivals` gives a task's rows and questions each once, in the order the driver gave them:
what it gave of them is a first part of the task's rows and questions given to the flow code
(`itemsOf`, each given once, `ReadersAgree.items_nodup`), as a reader of the task gives them. -/
theorem Reachable.rows_in_order {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    ∀ a ∈ s.arrivalsMade, ∀ key, a.taken.filter (ArrivalItem.ofReader key) <+: s.itemsOf key := fun a mem key =>
  (h.arrivalsHold.agree.each a mem).first key

/-- An `Arrivals` gives a task's result only after every row and every question of the task: what it
gave before the result holds each row and each question of the task given to the flow code, in the
order the driver gave them, and what it gave after the result none. -/
theorem Reachable.result_after_items {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    ∀ a ∈ s.arrivalsMade, ∀ key pre post, a.taken = pre ++ ({ key := key } : ArrivalItem) :: post →
      pre.filter (ArrivalItem.ofReader key) = s.itemsOf key ∧ post.filter (ArrivalItem.ofReader key) = [] :=
  fun a mem _ _ _ split => (h.arrivalsHold.agree.each a mem).around split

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
  have fresh : ∀ x, s.offers a x = true → x ∉ a.taken := fun x offers => ha.untaken offers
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
    rcases record_waits_open h.keys hold.results held offers unrecorded unlost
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

/-- A flow call that ends cancels nothing by closing its readers and its `Arrivals`: the
keys its end adds to the cancels are each the key of a `cancelUnawaited` task the flow call created or
waited for, and there are none unless it ends `closed`. -/
theorem endCall_cancels (s : FlowDriverState) (call : FlowCallPath) (state : FlowCallState) :
    (∀ key ∈ (s.endCall call state).cancels ++ (s.endCall call state).toCancel, key ∈ s.cancels ++ s.toCancel
        ∨ (state = .closed ∧ ∃ found, s.callOf call = some found ∧ key ∈ found.cancelUnawaitedKeys))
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
        obtain ⟨within, cancels, toCancel⟩ := each (found.cancelUnawaitedKeys.mergeSort fun a b => decide (a ≤ b))
          { (s.setCall call fun c => { c with state := state }) with
            running := s.running - 1, readers := closeReadersOf s.readers call,
            arrivalsMade := closeArrivalsOf s.arrivalsMade call }
        refine ⟨fun key mem => ?_, cancels, toCancel⟩
        rcases within key mem with old | sorted
        · exact Or.inl old
        · exact Or.inr ⟨by simpa using closed, found, isFound, (List.mergeSort_perm _ _).subset sorted⟩
      · rw [ite_eq_right closed]
        exact ⟨fun key mem => Or.inl mem, List.suffix_refl _, List.prefix_refl _⟩


/-! ## What the calls of an `Arrivals` give the queue -/

theorem nextArrival_grows (s : FlowDriverState) (env : ArrivalsEnv) (call : FlowCallPath) (id : Nat) :
    Grows s (s.nextArrival env call id).1 := by
  obtain ⟨_, _, eq⟩ := nextArrival_advanced s env call id
  rw [eq]
  exact Grows.same rfl rfl rfl

theorem nextArrival_sent (s : FlowDriverState) (env : ArrivalsEnv) (call : FlowCallPath) (id : Nat) :
    (s.nextArrival env call id).1.sent = s.sent := by
  obtain ⟨_, _, eq⟩ := nextArrival_advanced s env call id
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
  cases other <;> rfl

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
  obtain ⟨_, _, eq⟩ := nextArrival_advanced s env call id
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

/-- info: 'Contraagent.FlowDriverState.Reachable.result_after_items' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.result_after_items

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
