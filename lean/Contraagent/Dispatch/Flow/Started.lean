import Contraagent.Dispatch.Flow.Arrivals

/-!
# The run tells the driver which tasks started, and what wakes an `Arrivals`

The run tells the driver of each task the queue starts in the current invocation (`started`), and
only `started` adds to the keys the driver holds as started (`startedKeys`): every other call
leaves them as they were (`create_startedKeys`, `give_startedKeys` and one such theorem for each
call; `started_keys` of `started` itself).

An `Arrivals` whose next read would not wait, whatever marks the run answers (`goesOn`), does not
wait when its flow code asks it (`goesOn_not_waits`): in the order its items arrive, an item the
driver gave is the next of one of its sources, or every source ended (`liveGoes`); and while it
follows its record at an item the record names, that item is not the next of one of its sources, or
the read waits for it no more (`recordDecided`): of a result or a question, its task started in the
current invocation or its result was given; of a row, its task's result was given, or its task
started and the row was given, for a row the run carried waits until it is given; of an outcome, it
was given. In every record the driver
reaches, an `Arrivals` that waits is not such an `Arrivals` (`Reachable.waiting_woken`): one that
waits has what one that waits has (`waitsFor`, `Reachable.waits_decided`), for every call leaves
each `Arrivals` that waits, and what a read of it decides by, as it was (`Calm`, `Unmoved`), but a
give of an item of a task it has a source of, the give of an outcome it has as a source
(`Calm.decided`), the run's word that such a task started, and a source added to it, each of which
wakes it (`wake`, `decided`, `addSource`).
-/

namespace Contraagent

namespace FlowDriverState

/-! ## Only `started` adds a key started -/

theorem enqueue_startedKeys (s : FlowDriverState) (key : Key) : (s.enqueue key).startedKeys = s.startedKeys := by
  rcases enqueue_cases s key with ⟨eq, _⟩ | ⟨_, _, _, eq⟩ | ⟨_, _, _, eq⟩ <;> rw [eq]

theorem cancelTask_startedKeys (s : FlowDriverState) (key : Key) : (s.cancelTask key).startedKeys = s.startedKeys := by
  rcases cancelTask_cases s key with ⟨_, eq⟩ | ⟨_, eq⟩ <;> rw [eq]

theorem ownWaited_startedKeys (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) :
    (s.ownWaited call key).startedKeys = s.startedKeys := by
  unfold FlowDriverState.ownWaited
  cases call with
  | none => rfl
  | some path => dsimp only; split <;> rfl

theorem create_startedKeys (s : FlowDriverState) (parent : Option FlowCallPath) :
    (s.create parent).1.startedKeys = s.startedKeys := by
  cases parent <;> rfl

theorem add_startedKeys (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) (cancellable : Bool) :
    (s.add call key cancellable).startedKeys = s.startedKeys := by
  unfold FlowDriverState.add
  rw [enqueue_startedKeys]
  unfold FlowDriverState.created
  cases call with
  | none => rfl
  | some path => dsimp only; split <;> rfl

theorem wait_startedKeys (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) :
    (s.wait call key).1.startedKeys = s.startedKeys := by
  unfold FlowDriverState.wait
  split
  · exact ownWaited_startedKeys s call key
  · dsimp only
    rw [enqueue_startedKeys]
    unfold FlowDriverState.waiting
    cases call <;> exact ownWaited_startedKeys s _ key

theorem waited_startedKeys (s : FlowDriverState) (call : Option FlowCallPath) (stop : Stop) (past : Bool) :
    (s.waited call stop past).1.startedKeys = s.startedKeys := by
  unfold FlowDriverState.waited
  cases call with
  | none => rfl
  | some path => dsimp only; split <;> rfl

theorem followUp_startedKeys (replay : List (Key × Nat)) (s : FlowDriverState) (result : FlowResult) :
    (followUp replay s result).startedKeys = s.startedKeys := by
  unfold FlowDriverState.followUp
  split <;> rfl

theorem give_startedKeys (s : FlowDriverState) : s.give.1.startedKeys = s.startedKeys := by
  have taken : s.takeNext.startedKeys = s.startedKeys := by
    unfold FlowDriverState.takeNext
    split <;> rfl
  have got : ∀ (t : FlowDriverState) (result : FlowResult), (t.got result).startedKeys = t.startedKeys :=
    fun t result => by unfold FlowDriverState.got; split <;> rfl
  rcases give_cases s with ⟨key, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨result, _, _, _, _, eq⟩ | ⟨result, _, _, _, eq⟩
    <;> rw [eq]
  all_goals first | rfl | exact (got _ _).trans taken

theorem cancelUnwaited_startedKeys (s : FlowDriverState) (key : Key) :
    (s.cancelUnwaited key).startedKeys = s.startedKeys := by
  rcases cancelUnwaited_cases s key with eq | ⟨_, _, _, eq⟩ | ⟨_, _, _, eq⟩ <;> rw [eq]

theorem cancelEach_startedKeys (s : FlowDriverState) (keys : List Key) :
    (keys.foldl FlowDriverState.cancelUnwaited s).startedKeys = s.startedKeys := by
  induction keys generalizing s with
  | nil => rfl
  | cons key rest ih => exact (ih _).trans (cancelUnwaited_startedKeys s key)

theorem endCall_startedKeys (s : FlowDriverState) (call : FlowCallPath) (state : FlowCallState) :
    (s.endCall call state).startedKeys = s.startedKeys := by
  unfold FlowDriverState.endCall
  split
  · rfl
  · dsimp only
    split
    · rfl
    · split
      · exact cancelEach_startedKeys _ _
      · rfl

theorem ended_startedKeys (s : FlowDriverState) (call : FlowCallPath) (how : TaskEnd) :
    (s.ended call how).1.startedKeys = s.startedKeys := by
  unfold FlowDriverState.ended
  split
  · rfl
  · split
    · rfl
    · exact endCall_startedKeys _ _ _

theorem closeEach_startedKeys (s : FlowDriverState) (paths : List FlowCallPath) :
    (paths.foldl (fun s path => s.endCall path .closed) s).startedKeys = s.startedKeys := by
  induction paths generalizing s with
  | nil => rfl
  | cons path rest ih => exact (ih _).trans (endCall_startedKeys s path .closed)

theorem closeStuck_startedKeys (s : FlowDriverState) (ready : Bool) :
    (s.closeStuck ready).1.startedKeys = s.startedKeys := by
  unfold FlowDriverState.closeStuck
  split <;> rfl

theorem endStuck_startedKeys (s : FlowDriverState) (ready : Bool) : (s.endStuck ready).startedKeys = s.startedKeys := by
  unfold FlowDriverState.endStuck
  split
  · rfl
  · exact closeEach_startedKeys { s with stuck := [] } _

theorem closeRest_startedKeys (s : FlowDriverState) : s.closeRest.startedKeys = s.startedKeys :=
  closeEach_startedKeys s _

theorem emitted_startedKeys (s : FlowDriverState) (key : Key) : (s.emitted key).startedKeys = s.startedKeys := by
  unfold FlowDriverState.emitted
  split <;> rfl

theorem iterate_startedKeys (s : FlowDriverState) (call : FlowCallPath) (key : Key) :
    (s.iterate call key).1.startedKeys = s.startedKeys := by
  unfold FlowDriverState.iterate
  dsimp only
  rw [enqueue_startedKeys]
  exact ownWaited_startedKeys s (some call) key

theorem nextRow_startedKeys (s : FlowDriverState) (call : FlowCallPath) (id : Nat) :
    (s.nextRow call id).1.startedKeys = s.startedKeys := by
  rcases nextRow_cases s call id with eq | eq <;> rw [eq]

theorem closeRows_startedKeys (s : FlowDriverState) (id : Nat) : (s.closeRows id).startedKeys = s.startedKeys := by
  rcases closeRows_cases s id with eq | ⟨_, _, _, _, eq⟩ | ⟨rows, _, _, _, _, _, eq⟩ <;> rw [eq]
  · rfl
  · exact cancelTask_startedKeys _ _

theorem addSource_startedKeys (s : FlowDriverState) (id : Nat) (source : ArrivalSource) :
    (s.addSource id source).startedKeys = s.startedKeys := by
  rcases addSource_cases s id source with eq | ⟨a, key, _, _, _, _, ⟨_, eq⟩ | ⟨_, eq⟩⟩ <;> rw [eq]
  · rw [enqueue_startedKeys, ownWaited_startedKeys]
    rfl
  · rfl

theorem addEach_startedKeys (s : FlowDriverState) (id : Nat) (sources : List ArrivalSource) :
    (sources.foldl (fun t source => t.addSource id source) s).startedKeys = s.startedKeys := by
  induction sources generalizing s with
  | nil => rfl
  | cons source rest ih => exact (ih _).trans (addSource_startedKeys s id source)

theorem arrivals_startedKeys (s : FlowDriverState) (call : FlowCallPath) (oracle : List ArrivalItem)
    (marks : List (Option ArrivalMark)) (sources : List ArrivalSource) :
    (s.arrivals call oracle marks sources).1.startedKeys = s.startedKeys := by
  rcases arrivals_cases s call oracle marks sources with ⟨eq, _⟩ | ⟨found, _, eq⟩ <;> rw [eq]
  exact addEach_startedKeys _ _ _

theorem nextArrival_startedKeys (s : FlowDriverState) (env : ArrivalsEnv) (call : FlowCallPath) (id : Nat) :
    (s.nextArrival env call id).1.startedKeys = s.startedKeys := by
  obtain ⟨_, _, _, _, eq⟩ := nextArrival_advanced s env call id
  rw [eq]

theorem letEach_startedKeys (s : FlowDriverState) (keys : List Key) :
    (keys.foldl FlowDriverState.letGo s).startedKeys = s.startedKeys := by
  induction keys generalizing s with
  | nil => rfl
  | cons key rest ih =>
    refine (ih _).trans ?_
    rcases letGo_cases s key with eq | ⟨_, _, eq⟩ <;> rw [eq]
    exact cancelTask_startedKeys _ _

theorem closeArrivals_startedKeys (s : FlowDriverState) (id : Nat) :
    (s.closeArrivals id).startedKeys = s.startedKeys := by
  rcases closeArrivals_cases s id with eq | ⟨a, _, _, eq⟩ <;> rw [eq]
  exact letEach_startedKeys (s.closedArrivals a) _

/-- A key the driver holds as started after a call it holds before, or the run told the driver of
it in that call (`started`). -/
theorem started_keys (s : FlowDriverState) (key : Key) :
    ∀ other ∈ (s.started key).startedKeys, other ∈ s.startedKeys ∨ other = key := by
  intro other mem
  unfold FlowDriverState.started at mem
  dsimp only at mem
  split at mem
  · exact Or.inl mem
  · rcases List.mem_append.mp mem with old | new
    · exact Or.inl old
    · exact Or.inr (List.mem_singleton.mp new)

/-! ## What wakes an `Arrivals` -/

/-- Whether a read of `a` in the order its items arrive would not wait: an item the driver gave is
the next of one of its sources, or every source of it ended. -/
def liveGoes (s : FlowDriverState) (a : Arrivals) : Bool :=
  s.gave.any (s.offers a) || a.sources.all (s.sourceOver a)

/-- The item the record of `a` names at its place, while `a` follows its record. -/
def recordItem (a : Arrivals) : Option ArrivalItem :=
  if a.follows then a.oracle[a.taken.length]? else none

/-- Whether a read waits no more for the item `item` that the record of an `Arrivals` names at its
place, whatever the run answers: an outcome or a deadline, once it was given; a result or a
question, once its task started in the current invocation or its result was given; a row, once its
task's result was given, or once its task started in the current invocation and the row was given,
for a row the run carried is lost to the record once given, and any other row once its task
started. -/
def recordDecided (s : FlowDriverState) (item : ArrivalItem) : Bool :=
  if item.notice.isSome || item.deadline.isSome then s.gave.contains item
  else if item.row.isSome then s.isDone item.key || (s.givenItem item && s.startedKeys.contains item.key)
  else s.startedKeys.contains item.key || s.isDone item.key

/-- Whether the next read of `a` would not wait, whatever marks the run answers: in the order its
items arrive, it would give an item or end (`liveGoes`); and while it follows its record and the
record names an item at its place, it would not wait for that item either: the item is not the next
of one of its sources, or the read waits for it no more (`recordDecided`). -/
def goesOn (s : FlowDriverState) (a : Arrivals) : Bool :=
  s.liveGoes a && match recordItem a with
    | some item => !s.offers a item || s.recordDecided item
    | none => true

/-- What an `Arrivals` that waits has: while it follows its record and the record names an item at
its place, that item is the next of one of its sources, and the read still waits for it
(`recordDecided`): of a result or a question, its task did not start in the current invocation and
its result was not given; of a row, its task's result was not given, and its task did not start or
the row was not given; of an outcome, it was not given. Else no item the driver gave is the next of
one of its sources, and not every source of it ended. -/
def waitsFor (s : FlowDriverState) (a : Arrivals) : Bool :=
  match recordItem a with
  | some item => s.offers a item && !s.recordDecided item
  | none => !s.liveGoes a

/-- An `Arrivals` that has what one that waits has would wait. -/
theorem waitsFor_goesOn {s : FlowDriverState} {a : Arrivals} (waits : s.waitsFor a = true) : s.goesOn a = false := by
  unfold waitsFor at waits
  unfold goesOn
  cases item : recordItem a with
  | none =>
    rw [item] at waits
    simp only [Bool.not_eq_true'] at waits
    rw [waits, Bool.false_and]
  | some i =>
    rw [item] at waits
    simp only [Bool.and_eq_true, Bool.not_eq_true'] at waits
    show (s.liveGoes a && (!s.offers a i || s.recordDecided i)) = false
    rw [waits.1, waits.2]
    simp

/-- A read of an `Arrivals` that follows its record at `item`, the next of one of its sources, waits
for it while it is neither available from the record nor lost to it: the read still waits for it. -/
theorem recordDecided_unlost {s : FlowDriverState} {env : ArrivalsEnv} {item : ArrivalItem} {mark : Option ArrivalMark}
    (unrecorded : s.fromRecord env item mark = false) (unlost : s.lost env item mark = false) :
    s.recordDecided item = false := by
  unfold lost at unlost
  unfold recordDecided
  by_cases point : (item.notice.isSome || item.deadline.isSome) = true
  · rw [ite_eq_left point] at unlost ⊢
    simp only [Bool.and_eq_false_iff, Bool.not_eq_false'] at unlost
    have uncounted : item.counted = false := by
      cases hn : item.notice <;> cases hd : item.deadline <;> simp_all [ArrivalItem.counted]
    rcases unlost with ungiven | recorded
    · rw [givenItem_uncounted s uncounted] at ungiven; exact ungiven
    · rw [unrecorded] at recorded; cases recorded
  · rw [ite_eq_right point] at unlost ⊢
    by_cases carried : env.carriedRow item = true
    · rw [ite_eq_left carried] at unlost
      simp only [unrecorded, Bool.not_false, Bool.and_true, Bool.or_eq_false_iff] at unlost
      have row : item.row.isSome = true := by
        unfold ArrivalsEnv.carriedRow carriedBelow at carried
        cases hr : item.row <;> simp_all
      simp [row, unlost.1, unlost.2]
    · rw [ite_eq_right carried] at unlost
      simp only [Bool.or_eq_false_iff, Bool.and_eq_false_iff, Bool.not_eq_false'] at unlost
      have undone : s.isDone item.key = false := by
        rcases unlost.2 with undone | recorded
        · exact undone
        · rw [unrecorded] at recorded; cases recorded
      split
      · rw [undone, unlost.1]; simp
      · rw [undone, unlost.1]; rfl

theorem liveNext_goes {s : FlowDriverState} {env : ArrivalsEnv} {a : Arrivals} {follows : Bool}
    (goes : s.liveGoes a = true) : (s.liveNext env a follows).2 ≠ .waits := by
  rcases liveNext_cases s env a follows with ⟨_, _, is⟩ | ⟨_, _, is⟩ | ⟨none, notOver, _⟩
  · rw [is]; nofun
  · rw [is]; nofun
  · unfold liveGoes at goes
    have unoffered : s.gave.any (s.offers a) = false :=
      List.any_eq_false.mpr fun item mem offers => by simpa [offers] using List.find?_eq_none.mp none item mem
    rw [unoffered, notOver] at goes
    cases goes

/-- A read of an `Arrivals` that goes on (`goesOn`) does not wait, whatever marks the run answers. -/
theorem goesOn_not_waits {s : FlowDriverState} {id : Nat} {a : Arrivals} (found : s.arrivalsOf id = some a)
    (goes : s.goesOn a = true) (env : ArrivalsEnv) : (s.nextArrival env a.call id).2 ≠ .waits := by
  unfold goesOn at goes
  simp only [Bool.and_eq_true] at goes
  rcases nextArrival_cases s env a.call id with ⟨_, ended | refused⟩
      | ⟨a', found', _, _, ⟨_, _, _, _, _, is⟩ | ⟨follows, _, _, is⟩ | ⟨follows, item, at_, offers, unrecorded, unlost, is⟩⟩
  · rw [ended]; nofun
  · rw [refused]; nofun
  · rw [is]; nofun
  · rw [found] at found'
    cases found'
    rw [is]; exact liveNext_goes goes.1
  · rw [found] at found'
    cases found'
    have record : recordItem a = some item := by simp [recordItem, follows, at_]
    rw [record] at goes
    have second := goes.2
    dsimp only at second
    rw [offers, recordDecided_unlost unrecorded unlost] at second
    cases second

/-! ## What a call leaves of an `Arrivals` that waits -/

/-- Whether `item` may be an item of a source of `a`: an outcome, of an outcome `a` has as a source;
a deadline, of a deadline `a` has as a source; a row, a result or a question, of a task `a` has a
source of. -/
def itemOf (s : FlowDriverState) (a : Arrivals) (item : ArrivalItem) : Bool :=
  match item.notice with
  | some place => a.sources.contains (.outcome item.key place)
  | none =>
    match item.deadline with
    | some d => a.sources.contains (.deadline d.1 d.2)
    | none => s.sourceOf a item.key

/-- `t` leaves of the `Arrivals` `a` what a read of it decides by: each `EmittedRows` it reads; of
each task it has a source of, the rows given, whether its result was given, and whether the run told
the driver it started; and the items given, with items that are none of its own after them
(`itemOf`). -/
structure Unmoved (s t : FlowDriverState) (a : Arrivals) : Prop where
  rows : t.emittedRows.filter a.reads = s.emittedRows.filter a.reads
  given : ∀ key, s.sourceOf a key = true →
    t.rowsGiven key = s.rowsGiven key ∧ t.isDone key = s.isDone key
      ∧ t.startedKeys.contains key = s.startedKeys.contains key
  gave : ∃ more, t.gave = s.gave ++ more ∧ ∀ item ∈ more, s.itemOf a item = false

theorem all_eq_of_mem {α : Type} {l : List α} {f g : α → Bool} (same : ∀ x ∈ l, f x = g x) : l.all f = l.all g := by
  induction l with
  | nil => rfl
  | cons x xs ih => rw [List.all_cons, List.all_cons, same x List.mem_cons_self, ih fun y mem => same y (List.mem_cons_of_mem _ mem)]

theorem any_reads (rows : List EmittedRows) (a : Arrivals) (q : EmittedRows → Bool) :
    rows.any (fun r => a.reads r && q r) = (rows.filter a.reads).any q := by
  induction rows with
  | nil => rfl
  | cons r rest ih =>
    rw [List.any_cons, List.filter_cons, ih]
    cases reads : a.reads r <;> simp

theorem all_reads (rows : List EmittedRows) {a : Arrivals} {id : Nat} (source : ArrivalSource.rows id ∈ a.sources)
    (q : EmittedRows → Bool) :
    rows.all (fun r => r.id != id || q r) = (rows.filter a.reads).all (fun r => r.id != id || q r) := by
  induction rows with
  | nil => rfl
  | cons r rest ih =>
    rw [List.all_cons, List.filter_cons, ih]
    cases reads : a.reads r
    · have differ : (r.id != id) = true := by
        refine bne_iff_ne.mpr fun same => ?_
        unfold Arrivals.reads at reads
        rw [same, List.contains_iff_mem.mpr source] at reads
        cases reads
      simp [differ]
    · simp

theorem reads_core {a b : Arrivals} (same : a.core = b.core) : a.reads = b.reads := by
  obtain ⟨_, _, _, sources, _⟩ := core_eq same
  funext r
  exact reads_of sources r

theorem Unmoved.readsOf {s t : FlowDriverState} {a b : Arrivals} (h : Unmoved s t a) (same : a.core = b.core)
    (key : Key) : t.readsOf b key = s.readsOf a key := by
  unfold FlowDriverState.readsOf
  rw [← reads_core same, any_reads, any_reads, h.rows]

theorem Unmoved.sourceOf {s t : FlowDriverState} {a b : Arrivals} (h : Unmoved s t a) (same : a.core = b.core)
    (key : Key) : t.sourceOf b key = s.sourceOf a key := by
  obtain ⟨_, _, _, sources, _⟩ := core_eq same
  unfold FlowDriverState.sourceOf
  rw [h.readsOf same, sources]

theorem offers_sourceOf {s : FlowDriverState} {a : Arrivals} {item : ArrivalItem} (offers : s.offers a item = true)
    (notice : item.notice = none) (deadline : item.deadline = none) : s.sourceOf a item.key = true := by
  rcases offers_cases offers with ⟨_, source, _, _⟩ | ⟨n, r, _, mem, reads, key, _⟩
  · unfold ArrivalItem.source at source
    rw [notice, deadline] at source
    dsimp only at source
    split at source
    · simp [FlowDriverState.sourceOf, source]
    · simp [FlowDriverState.sourceOf, source]
  · unfold FlowDriverState.sourceOf FlowDriverState.readsOf
    simp only [Bool.or_eq_true]
    exact Or.inl (Or.inr (List.any_eq_true.mpr ⟨r, mem, by simp [reads, key]⟩))

/-- An item that is the next of a source of `a` is an item of a source of `a`. -/
theorem offers_itemOf {s : FlowDriverState} {a : Arrivals} {item : ArrivalItem} (offers : s.offers a item = true) :
    s.itemOf a item = true := by
  unfold itemOf
  cases notice : item.notice with
  | none =>
    cases deadline : item.deadline with
    | none => exact offers_sourceOf offers notice deadline
    | some d =>
      rcases offers_cases offers with ⟨_, source, _, _⟩ | ⟨_, _, _, _, _, _, _, _, counted⟩
      · unfold ArrivalItem.source at source
        rw [notice, deadline] at source
        simpa [List.contains_iff_mem] using source
      · rw [(counted_fields counted).2.2] at deadline; cases deadline
  | some place =>
    rcases offers_cases offers with ⟨_, source, _, _⟩ | ⟨_, _, _, _, _, _, _, _, counted⟩
    · rw [source_outcome notice] at source
      simpa [List.contains_iff_mem] using source
    · rw [(counted_fields counted).1] at notice; cases notice

theorem Unmoved.itemOf {s t : FlowDriverState} {a b : Arrivals} (h : Unmoved s t a) (same : a.core = b.core)
    (item : ArrivalItem) : t.itemOf b item = s.itemOf a item := by
  obtain ⟨_, _, _, sources, _⟩ := core_eq same
  unfold FlowDriverState.itemOf
  cases item.notice with
  | some place => rw [sources]
  | none =>
    cases item.deadline with
    | some d => dsimp only; rw [sources]
    | none => exact h.sourceOf same _

/-- An item of a source of `a` was given after `t` as it was after `s`. -/
theorem Unmoved.contains {s t : FlowDriverState} {a : Arrivals} (h : Unmoved s t a) {item : ArrivalItem}
    (its : s.itemOf a item = true) : t.gave.contains item = s.gave.contains item := by
  obtain ⟨more, gave, other⟩ := h.gave
  rw [gave]
  have notMore : item ∉ more := fun mem => by rw [other item mem] at its; cases its
  simp [notMore]

theorem Unmoved.offers {s t : FlowDriverState} {a b : Arrivals} (h : Unmoved s t a) (same : a.core = b.core)
    (item : ArrivalItem) : t.offers b item = s.offers a item := by
  obtain ⟨_, _, _, sources, taken, _⟩ := core_eq same
  unfold FlowDriverState.offers
  cases item.row with
  | none => rw [sources, taken]
  | some n =>
    dsimp only
    have each : ∀ (u : FlowDriverState) (c : Arrivals), u.emittedRows.any (fun rows =>
        c.reads rows && rows.key == item.key && rows.state == .«open» && rows.taken == n)
        = (u.emittedRows.filter c.reads).any (fun rows => rows.key == item.key && rows.state == .«open» && rows.taken == n) := by
      intro u c
      rw [← any_reads]
      congr 1
      funext rows
      simp only [Bool.and_assoc]
    rw [each, each, ← reads_core same, h.rows]

/-- `EmittedRows.next` ends `rows` by what a read of an `Arrivals` decides by. -/
theorem next_ended_iff (rows : EmittedRows) (count : Nat) (over : Bool) :
    ((rows.next count over).2 == .ended) = (rows.state != .«open» || (!decide (rows.taken < count) && over)) := by
  unfold EmittedRows.next
  by_cases opened : (rows.state != .«open») = true
  · simp [opened]
  · rw [ite_eq_right opened]
    simp only [Bool.not_eq_true] at opened
    rw [opened, Bool.false_or]
    by_cases fresh : rows.taken < count
    · rw [ite_eq_left fresh]; simp [fresh]
    · rw [ite_eq_right fresh]
      cases over <;> simp [fresh]

theorem Unmoved.sourceOver {s t : FlowDriverState} {a b : Arrivals} (h : Unmoved s t a) (same : a.core = b.core)
    {source : ArrivalSource} (mem : source ∈ a.sources) : t.sourceOver b source = s.sourceOver a source := by
  obtain ⟨_, _, _, _, taken, _⟩ := core_eq same
  cases source with
  | result key => simp [FlowDriverState.sourceOver, taken]
  | outcome key place => simp [FlowDriverState.sourceOver, taken]
  | deadline call number => simp [FlowDriverState.sourceOver, taken]
  | asks key =>
    have source : s.sourceOf a key = true := by simp [FlowDriverState.sourceOf, mem]
    obtain ⟨_, done, _⟩ := h.given key source
    obtain ⟨more, gave, other⟩ := h.gave
    simp only [FlowDriverState.sourceOver, done, gave, taken, List.all_append]
    congr 1
    refine (Bool.and_eq_left_iff_imp.mpr fun _ => List.all_eq_true.mpr fun x xMem => ?_)
    have notOf := other x xMem
    cases row : x.row with
    | some _ => simp
    | none =>
      by_cases isAsks : x.source = .asks key
      · obtain ⟨notice, deadline⟩ : x.notice = none ∧ x.deadline = none := by
          obtain ⟨k, r, nt, q, d⟩ := x
          cases nt <;> cases d <;> simp_all [ArrivalItem.source]
        have keyIs : x.key = key := by
          obtain ⟨k, r, nt, q, d⟩ := x
          cases nt <;> cases q <;> cases d <;> simp_all [ArrivalItem.source]
        unfold FlowDriverState.itemOf at notOf
        simp only [notice, deadline, keyIs] at notOf
        rw [notOf] at source; cases source
      · simp [isAsks]
  | rows id =>
    simp only [FlowDriverState.sourceOver]
    rw [all_reads t.emittedRows mem, all_reads s.emittedRows mem, h.rows]
    refine all_eq_of_mem fun r held => ?_
    have reads : a.reads r = true := (List.mem_filter.mp held).2
    have source : s.sourceOf a r.key = true := by
      unfold FlowDriverState.sourceOf FlowDriverState.readsOf
      simp only [Bool.or_eq_true]
      exact Or.inl (Or.inr (List.any_eq_true.mpr ⟨r, (List.mem_filter.mp held).1, by simp [reads]⟩))
    obtain ⟨rows, done, _⟩ := h.given r.key source
    rw [next_ended_iff, next_ended_iff, rows, done]

theorem Unmoved.liveGoes {s t : FlowDriverState} {a b : Arrivals} (h : Unmoved s t a) (same : a.core = b.core) :
    t.liveGoes b = s.liveGoes a := by
  obtain ⟨_, _, _, sources, _⟩ := core_eq same
  obtain ⟨more, gave, other⟩ := h.gave
  unfold FlowDriverState.liveGoes
  have unoffered : more.any (s.offers a) = false :=
    List.any_eq_false.mpr fun item mem offers => by
      have none := other item mem
      rw [offers_itemOf offers] at none
      cases none
  have offered : t.gave.any (t.offers b) = s.gave.any (s.offers a) := by
    rw [gave, List.any_append]
    have : t.offers b = s.offers a := funext (h.offers same)
    rw [this, unoffered, Bool.or_false]
  rw [offered, sources]
  congr 1
  exact all_eq_of_mem fun source mem => h.sourceOver same (by rw [sources]; exact mem)

theorem Unmoved.waitsFor {s t : FlowDriverState} {a b : Arrivals} (h : Unmoved s t a) (same : a.core = b.core) :
    t.waitsFor b = s.waitsFor a := by
  obtain ⟨_, _, _, _, taken, oracle, follows, _⟩ := core_eq same
  have record : recordItem b = recordItem a := by simp [recordItem, taken, oracle, follows]
  unfold FlowDriverState.waitsFor
  rw [record]
  cases recordItem a with
  | none => rw [h.liveGoes same]
  | some item =>
    dsimp only
    rw [h.offers same]
    cases offers : s.offers a item
    · rfl
    · unfold recordDecided
      by_cases point : (item.notice.isSome || item.deadline.isSome) = true
      · rw [ite_eq_left point, ite_eq_left point, h.contains (offers_itemOf offers)]
      · rw [ite_eq_right point, ite_eq_right point]
        simp only [Bool.or_eq_true, not_or, Bool.not_eq_true, Option.isSome_eq_false_iff, Option.isNone_iff_eq_none]
          at point
        obtain ⟨rows, done, started⟩ := h.given item.key (offers_sourceOf offers point.1 point.2)
        have given : t.givenItem item = s.givenItem item := by
          unfold FlowDriverState.givenItem
          split
          · cases item.row with
            | none => simp [done]
            | some n => simp only; rw [show t.rowsGiven item.key = s.rowsGiven item.key from rows]
          · exact h.contains (offers_itemOf offers)
        rw [done, started, given]

theorem Unmoved.trans {s t u : FlowDriverState} {a b : Arrivals} (first : Unmoved s t a) (same : a.core = b.core)
    (second : Unmoved t u b) : Unmoved s u a := by
  refine ⟨?_, fun key source => ?_, ?_⟩
  · rw [reads_core same, second.rows, ← reads_core same, first.rows]
  · have source' : t.sourceOf b key = true := by rw [first.sourceOf same]; exact source
    obtain ⟨r₁, d₁, s₁⟩ := first.given key source
    obtain ⟨r₂, d₂, s₂⟩ := second.given key source'
    exact ⟨r₂.trans r₁, d₂.trans d₁, s₂.trans s₁⟩
  · obtain ⟨m₁, g₁, o₁⟩ := first.gave
    obtain ⟨m₂, g₂, o₂⟩ := second.gave
    refine ⟨m₁ ++ m₂, by rw [g₂, g₁, List.append_assoc], fun item mem => ?_⟩
    rcases List.mem_append.mp mem with old | new
    · exact o₁ item old
    · rw [← first.itemOf same]; exact o₂ item new

/-- `t` leaves each `Arrivals` that waits in it as it was in `s`, where it waited too, and what a read
of it decides by (`Unmoved`). -/
def Calm (s t : FlowDriverState) : Prop :=
  ∀ b ∈ t.arrivalsMade, b.waiting = true →
    ∃ a ∈ s.arrivalsMade, a.waiting = true ∧ a.core = b.core ∧ Unmoved s t a

theorem Calm.trans {s t u : FlowDriverState} (first : Calm s t) (second : Calm t u) : Calm s u := by
  intro c mem waits
  obtain ⟨b, held, bWaits, bCore, moved⟩ := second c mem waits
  obtain ⟨a, aHeld, aWaits, aCore, moved'⟩ := first b held bWaits
  exact ⟨a, aHeld, aWaits, aCore.trans bCore, moved'.trans aCore moved⟩

/-- A call that leaves each `Arrivals` that waits after it as it was, the `EmittedRows` each such one
reads, the items given, the rows given, the results given and the keys started is calm. -/
theorem Calm.of {s t : FlowDriverState} (calm : ∀ b ∈ t.arrivalsMade, b.waiting = true → b ∈ s.arrivalsMade)
    (rows : ∀ b ∈ t.arrivalsMade, b.waiting = true → t.emittedRows.filter b.reads = s.emittedRows.filter b.reads)
    (gave : t.gave = s.gave) (given : t.emittedGiven = s.emittedGiven) (done : t.done = s.done)
    (started : t.startedKeys = s.startedKeys) : Calm s t := by
  intro b mem waits
  refine ⟨b, calm b mem waits, waits, rfl, rows b mem waits, fun key _ => ?_, ⟨[], by rw [gave, List.append_nil], nofun⟩⟩
  simp [FlowDriverState.rowsGiven, FlowDriverState.isDone, given, done, started]

theorem Calm.quiet {s t : FlowDriverState} (quiet : Quiet s t)
    (rows : ∀ b ∈ t.arrivalsMade, b.waiting = true → t.emittedRows.filter b.reads = s.emittedRows.filter b.reads)
    (started : t.startedKeys = s.startedKeys) : Calm s t :=
  Calm.of quiet.calm rows quiet.sameGave quiet.given quiet.sameDone started

/-- A call that changes no `EmittedRows` and adds no key started, and that is quiet, is calm. -/
theorem Calm.still {s t : FlowDriverState} (quiet : Quiet s t) (rows : t.emittedRows = s.emittedRows)
    (started : t.startedKeys = s.startedKeys) : Calm s t :=
  Calm.quiet quiet (fun _ _ _ => by rw [rows]) started

/-- A call about the questions wakes no `Arrivals` and leaves each as it was. -/
theorem AsksOnly.calm {s t : FlowDriverState} (only : AsksOnly s t) : Calm s t := by
  have rows : t.emittedRows = s.emittedRows := by rw [only]
  have started : t.startedKeys = s.startedKeys := by rw [only]
  exact Calm.still only.quiet rows started

/-- A wait for an outcome wakes no `Arrivals` and leaves each as it was. -/
theorem OutcomesOnly.calm {s t : FlowDriverState} (only : OutcomesOnly s t) : Calm s t := by
  have rows : t.emittedRows = s.emittedRows := by rw [only]
  have started : t.startedKeys = s.startedKeys := by rw [only]
  exact Calm.still only.quiet rows started

/-- An `EmittedRows` that a call changes as `f` keeps the rows each `Arrivals` reads that `f` leaves
as they were. -/
theorem filter_reads_map (rows : List EmittedRows) (f : EmittedRows → EmittedRows) (b : Arrivals)
    (ids : ∀ r, (f r).id = r.id) (kept : ∀ r ∈ rows, b.reads r = true → f r = r) :
    (rows.map f).filter b.reads = rows.filter b.reads := by
  induction rows with
  | nil => rfl
  | cons r rest ih =>
    rw [List.map_cons, List.filter_cons, List.filter_cons, ih fun r' mem => kept r' (List.mem_cons_of_mem _ mem)]
    have same : b.reads (f r) = b.reads r := by simp [Arrivals.reads, ids]
    rw [same]
    cases reads : b.reads r
    · rfl
    · simp only [↓reduceIte]
      rw [kept r List.mem_cons_self reads]

/-! ## The calls that leave each `Arrivals` that waits as it was -/

/-- No read waits on an `EmittedRows` that an `Arrivals` reads. -/
def ReadsCalm (s : FlowDriverState) : Prop :=
  ∀ b ∈ s.arrivalsMade, ∀ r ∈ s.emittedRows, b.reads r = true → r.waiting = false

theorem ArrivalsAgree.readsCalm {s : FlowDriverState} (h : ArrivalsAgree s) : ReadsCalm s :=
  fun b held r mem reads => ((h.each b held).read r mem reads).2.1

/-- A call that changes no `EmittedRows`, gives nothing, adds no key started, and leaves each
`Arrivals` that waits after it as it was is calm. -/
theorem Calm.unread {s t : FlowDriverState} (calm : ∀ b ∈ t.arrivalsMade, b.waiting = true → b ∈ s.arrivalsMade)
    (rows : t.emittedRows = s.emittedRows) (gave : t.gave = s.gave) (given : t.emittedGiven = s.emittedGiven)
    (done : t.done = s.done) (started : t.startedKeys = s.startedKeys) : Calm s t :=
  Calm.of calm (fun _ _ _ => by rw [rows]) gave given done started

theorem unwaitRows_reads {s : FlowDriverState} (h : ReadsCalm s) {b : Arrivals} (held : b ∈ s.arrivalsMade)
    (affected : FlowCallPath → Bool) : (unwaitRows s.emittedRows affected).filter b.reads = s.emittedRows.filter b.reads :=
  filter_reads_map _ _ b (fun r => by split <;> rfl) fun r mem reads => by
    split
    · exact unwaited_of r (h b held r mem reads)
    · rfl

theorem Calm.cancelled {s : FlowDriverState} (h : ReadsCalm s) (call : FlowCallPath) : Calm s (s.cancelled call) :=
  Calm.quiet (cancelled_quiet s call)
    (fun b mem waits => unwaitRows_reads h ((cancelled_quiet s call).calm b mem waits) (· == call)) rfl

theorem Calm.closeStuck {s : FlowDriverState} (h : ReadsCalm s) (ready : Bool) : Calm s (s.closeStuck ready).1 := by
  refine Calm.quiet (stuck_quiet s ready) (fun b mem waits => ?_) (closeStuck_startedKeys s ready)
  have held := (stuck_quiet s ready).calm b mem waits
  unfold FlowDriverState.closeStuck
  split
  · rfl
  · exact unwaitRows_reads h held _

theorem Calm.cancelRest {s : FlowDriverState} (h : ReadsCalm s) : Calm s s.cancelRest :=
  Calm.quiet (cancelRest_quiet s)
    (fun b mem waits => unwaitRows_reads h ((cancelRest_quiet s).calm b mem waits) fun _ => true) rfl

theorem cancelUnwaited_made (s : FlowDriverState) (key : Key) :
    (s.cancelUnwaited key).arrivalsMade = s.arrivalsMade ∧ (s.cancelUnwaited key).emittedRows = s.emittedRows := by
  rcases cancelUnwaited_cases s key with eq | ⟨_, _, _, eq⟩ | ⟨_, _, _, eq⟩ <;> rw [eq] <;> exact ⟨rfl, rfl⟩

theorem cancelEach_made (s : FlowDriverState) (keys : List Key) :
    (keys.foldl FlowDriverState.cancelUnwaited s).arrivalsMade = s.arrivalsMade
      ∧ (keys.foldl FlowDriverState.cancelUnwaited s).emittedRows = s.emittedRows := by
  induction keys generalizing s with
  | nil => exact ⟨rfl, rfl⟩
  | cons key rest ih =>
    obtain ⟨made, rows⟩ := ih (s.cancelUnwaited key)
    exact ⟨made.trans (cancelUnwaited_made s key).1, rows.trans (cancelUnwaited_made s key).2⟩

/-- What `endCall` does to the `Arrivals` and the `EmittedRows`: nothing, or it closes those of the
flow call. -/
theorem endCall_made (s : FlowDriverState) (call : FlowCallPath) (state : FlowCallState) :
    ((s.endCall call state).arrivalsMade = s.arrivalsMade ∧ (s.endCall call state).emittedRows = s.emittedRows)
      ∨ ((s.endCall call state).arrivalsMade = closeArrivalsOf s.arrivalsMade call
        ∧ (s.endCall call state).emittedRows = closeRowsOf s.emittedRows call) := by
  unfold FlowDriverState.endCall
  split
  · exact Or.inl ⟨rfl, rfl⟩
  · dsimp only
    split
    · exact Or.inl ⟨rfl, rfl⟩
    · split
      · exact Or.inr (cancelEach_made _ _)
      · exact Or.inr ⟨rfl, rfl⟩

/-- The end of a flow call closes its `Arrivals`, which wait no more, and the `EmittedRows` it
created; no other `Arrivals` reads one of those. -/
theorem Calm.endCall {s : FlowDriverState} (h : ArrivalsHold s) (call : FlowCallPath) (state : FlowCallState) :
    Calm s (s.endCall call state) := by
  refine Calm.quiet (endCall_quiet s call state) (fun b mem waits => ?_) (endCall_startedKeys s call state)
  have held := (endCall_quiet s call state).calm b mem waits
  rcases endCall_made s call state with ⟨_, rows⟩ | ⟨made, rows⟩
  · rw [rows]
  · rw [rows]
    rw [made] at mem
    obtain ⟨a, aHeld, is⟩ := List.mem_map.mp mem
    have other : ¬(a.call == call && a.state == .«open») = true := by
      intro closes
      rw [ite_eq_left closes] at is
      rw [← is] at waits
      cases waits
    rw [ite_eq_right other] at is
    subst is
    have opened := (h.waits a held waits).1
    have differ : a.call ≠ call := fun same => other (by simp [same, opened])
    refine filter_reads_map _ _ a (fun r => by split <;> rfl) fun r rMem reads => ?_
    have rCall := ((h.agree.each a held).read r rMem reads).1
    rw [ite_eq_right (by simp [rCall, differ])]

theorem Calm.closeEach {s : FlowDriverState} (h : ArrivalsHold s) (paths : List FlowCallPath) :
    Calm s (paths.foldl (fun s path => s.endCall path .closed) s) := by
  induction paths generalizing s with
  | nil => exact Calm.unread (fun _ mem _ => mem) rfl rfl rfl rfl rfl
  | cons path rest ih =>
    exact (Calm.endCall h path .closed).trans (ih (h.quiet (endCall_quiet s path .closed)))

theorem Calm.ended {s : FlowDriverState} (h : ArrivalsHold s) (call : FlowCallPath) (how : TaskEnd) :
    Calm s (s.ended call how).1 := by
  unfold FlowDriverState.ended
  split
  · exact Calm.unread (fun _ mem _ => mem) rfl rfl rfl rfl rfl
  · split
    · exact Calm.unread (fun _ mem _ => mem) rfl rfl rfl rfl rfl
    · exact Calm.endCall h _ _

theorem Calm.endStuck {s : FlowDriverState} (h : ArrivalsHold s) (ready : Bool) : Calm s (s.endStuck ready) := by
  have cleared : Calm s { s with stuck := [] } := Calm.unread (fun _ mem _ => mem) rfl rfl rfl rfl rfl
  unfold FlowDriverState.endStuck
  split
  · exact cleared
  · exact cleared.trans (Calm.closeEach (s := { s with stuck := [] }) (h.quiet (t := { s with stuck := [] })
      (Quiet.same rfl rfl rfl rfl (fun _ => rfl) rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem))) _)

theorem Calm.iterate {s : FlowDriverState} (h : ArrivalsAgree s) (call : FlowCallPath) (key : Key) :
    Calm s (s.iterate call key).1 := by
  refine Calm.quiet (iterate_quiet s call key) (fun b mem waits => ?_) (iterate_startedKeys s call key)
  have held := (iterate_quiet s call key).calm b mem waits
  have rowsIs : (s.iterate call key).1.emittedRows = s.emittedRows ++ [{ id := s.emittedIds, key := key, call := call }] := by
    unfold FlowDriverState.iterate
    dsimp only
    rw [enqueue_rows, (ownWaited_rows _ _ _).1, (ownWaited_rows _ _ _).2]
  rw [rowsIs, List.filter_append]
  have unread : b.reads { id := s.emittedIds, key := key, call := call } = false := by
    cases reads : b.reads { id := s.emittedIds, key := key, call := call }
    · rfl
    · have below := (h.each b held).rowIds s.emittedIds (by simpa [Arrivals.reads, List.contains_iff_mem] using reads)
      omega
  simp [unread]

theorem Calm.nextRow {s : FlowDriverState} (call : FlowCallPath) (id : Nat) : Calm s (s.nextRow call id).1 := by
  refine Calm.quiet (nextRow_quiet s call id) (fun b mem waits => ?_) (nextRow_startedKeys s call id)
  have held := (nextRow_quiet s call id).calm b mem waits
  rcases nextRow_unread s call id with same | ⟨unread, eq⟩
  · rw [same]
  · rw [eq]
    refine filter_reads_map _ _ b (fun r => by split; exact next_id _ _ _; rfl) fun r rMem reads => ?_
    refine ite_eq_right fun its => ?_
    have read : s.inArrivals id = true := by
      rw [← beq_iff_eq.mp its]
      exact List.any_eq_true.mpr ⟨b, held, by simpa [Arrivals.reads] using reads⟩
    rw [unread] at read
    cases read

theorem Calm.closeRows {s : FlowDriverState} (h : ArrivalsHold s) (id : Nat) : Calm s (s.closeRows id) := by
  refine Calm.quiet (closeRows_quiet s id) (fun b mem waits => ?_) (closeRows_startedKeys s id)
  have held := (closeRows_quiet s id).calm b mem waits
  have opened := (h.waits b held waits).1
  have closed : s.readByOpen id = false → (s.closedRows id).emittedRows.filter b.reads = s.emittedRows.filter b.reads :=
    fun unread => filter_reads_map _ _ b (fun r => by split <;> rfl) fun r rMem reads => by
      refine ite_eq_right fun its => ?_
      have read : s.readByOpen id = true := by
        rw [← beq_iff_eq.mp its]
        exact List.any_eq_true.mpr ⟨b, held, by simpa [Arrivals.reads, opened] using reads⟩
      rw [unread] at read
      cases read
  rcases closeRows_cases s id with eq | ⟨_, _, _, unread, eq⟩ | ⟨rows, _, _, unread, _, _, eq⟩ <;> rw [eq]
  · exact closed unread
  · rw [show ((s.closedRows id).cancelTask rows.key).emittedRows = (s.closedRows id).emittedRows by
      rcases cancelTask_cases (s.closedRows id) rows.key with ⟨_, eq'⟩ | ⟨_, eq'⟩ <;> rw [eq']]
    exact closed unread

/-- A give wakes each `Arrivals` that waits with a source of the given item's task, and changes,
of the others, nothing a read of them decides by. -/
theorem Calm.giveRow {s : FlowDriverState} (h : ReadsCalm s) (key : Key) : Calm s (s.giveRow key) := by
  intro b mem waits
  obtain ⟨held, unsourced⟩ := wake_calm s key mem waits
  refine ⟨b, held, waits, rfl, ⟨?_, fun other source => ?_, ⟨[{ key := key, row := some (s.rowsGiven key) }], rfl, ?_⟩⟩⟩
  · refine filter_reads_map _ _ b (fun r => by split <;> rfl) fun r rMem reads => ?_
    refine ite_eq_right fun its => ?_
    simp only [Bool.and_eq_true] at its
    rw [h b held r rMem reads] at its
    cases its.1.2
  · have differ : other ≠ key := fun same => by rw [same, unsourced] at source; cases source
    refine ⟨by rw [rowsGiven_giveRow, ite_eq_right differ], rfl, rfl⟩
  · intro item itemMem
    simp only [List.mem_singleton] at itemMem
    rw [itemMem]
    exact unsourced

theorem Calm.got {s : FlowDriverState} (h : ReadsCalm s) (result : FlowResult) : Calm s (s.got result) := by
  unfold FlowDriverState.got
  split
  · exact Calm.unread (fun _ mem _ => mem) rfl rfl rfl rfl rfl
  · intro b mem waits
    obtain ⟨held, unsourced⟩ := wake_calm s result.key mem waits
    refine ⟨b, held, waits, rfl, ⟨?_, fun other source => ?_, ⟨[{ key := result.key }], rfl, ?_⟩⟩⟩
    · refine filter_reads_map _ _ b (fun r => by split <;> rfl) fun r rMem reads => ?_
      refine ite_eq_right fun its => ?_
      simp only [Bool.and_eq_true] at its
      rw [h b held r rMem reads] at its
      cases its.2
    · have differ : other ≠ result.key := fun same => by rw [same, unsourced] at source; cases source
      refine ⟨rfl, ?_, rfl⟩
      show (s.done.filter (·.key != result.key) ++ [result]).any (·.key == other) = s.isDone other
      rw [any_done_got]
      simp [FlowDriverState.isDone, differ]
    · intro item itemMem
      simp only [List.mem_singleton] at itemMem
      rw [itemMem]
      exact unsourced

theorem Calm.give {s : FlowDriverState} (h : ReadsCalm s) : Calm s s.give.1 := by
  rcases give_cases s with ⟨key, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨result, _, _, _, _, eq⟩ | ⟨result, _, _, _, eq⟩
    <;> rw [eq]
  · exact Calm.trans (s := s) (t := { s with emittedKept := rest })
      (Calm.unread (fun _ mem _ => mem) rfl rfl rfl rfl rfl) (Calm.giveRow (s := { s with emittedKept := rest }) h key)
  · exact Calm.unread (fun _ mem _ => mem) rfl rfl rfl rfl rfl
  · exact Calm.giveRow h result.key
  · have taken : Calm s s.takeNext := by
      unfold FlowDriverState.takeNext
      split <;> exact Calm.unread (fun _ mem _ => mem) rfl rfl rfl rfl rfl
    have same : ReadsCalm s.takeNext := by
      unfold FlowDriverState.takeNext
      split <;> exact h
    exact taken.trans (Calm.got same result)

/-- The run's word that a task started wakes each `Arrivals` that waits with a source of the task,
and changes, of the others, nothing a read of them decides by. -/
theorem Calm.started (s : FlowDriverState) (key : Key) : Calm s (s.started key) := by
  intro b mem waits
  obtain ⟨held, unsourced⟩ := wake_calm s key mem waits
  refine ⟨b, held, waits, rfl, ⟨rfl, fun other source => ⟨rfl, rfl, ?_⟩, ⟨[], by simp [FlowDriverState.started], nofun⟩⟩⟩
  have differ : other ≠ key := fun same => by rw [same, unsourced] at source; cases source
  show (if s.startedKeys.contains key then s.startedKeys else s.startedKeys ++ [key]).contains other
    = s.startedKeys.contains other
  split
  · rfl
  · simp [differ]

theorem Calm.addSource (s : FlowDriverState) (id : Nat) (source : ArrivalSource) : Calm s (s.addSource id source) := by
  rcases addSource_cases s id source with eq | ⟨a, key, _, _, _, _, ⟨_, eq⟩ | ⟨_, eq⟩⟩ <;> rw [eq]
  · exact Calm.unread (fun _ mem _ => mem) rfl rfl rfl rfl rfl
  rotate_left
  · refine Calm.unread (fun b mem waits => ?_) rfl rfl rfl rfl rfl
    obtain ⟨b₀, held, is⟩ := List.mem_map.mp mem
    by_cases its : (b₀.id == id) = true
    · rw [ite_eq_left its] at is
      rw [← is] at waits
      cases waits
    · rw [ite_eq_right its] at is
      rw [← is]
      exact held
  · let u := s.setArrivals id fun b => { b with sources := b.sources ++ [source], waiting := false }
    have later := (ownWaited_quiet u (some a.call) key).trans (enqueue_quiet _ key)
    have rows : ((u.ownWaited (some a.call) key).enqueue key).emittedRows = s.emittedRows := by
      rw [enqueue_rows, (ownWaited_rows _ _ _).1]
      rfl
    have started : ((u.ownWaited (some a.call) key).enqueue key).startedKeys = s.startedKeys := by
      rw [enqueue_startedKeys, ownWaited_startedKeys]
      rfl
    refine Calm.unread (fun b mem waits => ?_) rows later.sameGave later.given later.sameDone started
    have back := later.calm b mem waits
    obtain ⟨b₀, held, is⟩ := List.mem_map.mp back
    by_cases its : (b₀.id == id) = true
    · rw [ite_eq_left its] at is
      rw [← is] at waits
      cases waits
    · rw [ite_eq_right its] at is
      rw [← is]
      exact held

theorem Calm.addEach (s : FlowDriverState) (id : Nat) (sources : List ArrivalSource) :
    Calm s (sources.foldl (fun t source => t.addSource id source) s) := by
  induction sources generalizing s with
  | nil => exact Calm.unread (fun _ mem _ => mem) rfl rfl rfl rfl rfl
  | cons source rest ih => exact (Calm.addSource s id source).trans (ih _)

theorem Calm.arrivals (s : FlowDriverState) (call : FlowCallPath) (oracle : List ArrivalItem) (marks : List (Option ArrivalMark))
    (sources : List ArrivalSource) : Calm s (s.arrivals call oracle marks sources).1 := by
  rcases arrivals_cases s call oracle marks sources with ⟨eq, _⟩ | ⟨found, _, eq⟩ <;> rw [eq]
  · exact Calm.unread (fun _ mem _ => mem) rfl rfl rfl rfl rfl
  · refine Calm.trans (s := s) (t := s.openArrivals call oracle marks found.arrivals)
      (Calm.unread (fun b mem waits => ?_) rfl rfl rfl rfl rfl) (Calm.addEach _ _ _)
    rcases List.mem_append.mp mem with old | new
    · exact old
    · simp only [List.mem_singleton] at new
      rw [new] at waits
      cases waits

theorem letEach_rows (s : FlowDriverState) (keys : List Key) :
    (keys.foldl FlowDriverState.letGo s).emittedRows = s.emittedRows := by
  induction keys generalizing s with
  | nil => rfl
  | cons key rest ih =>
    refine (ih _).trans ?_
    rcases letGo_cases s key with eq | ⟨_, _, eq⟩ <;> rw [eq]
    rcases cancelTask_cases s key with ⟨_, eq'⟩ | ⟨_, eq'⟩ <;> rw [eq']

theorem Calm.closeArrivals {s : FlowDriverState} (h : ArrivalsAgree s) (id : Nat) : Calm s (s.closeArrivals id) := by
  rcases closeArrivals_cases s id with eq | ⟨a, found, _, eq⟩ <;> rw [eq]
  · exact Calm.unread (fun _ mem _ => mem) rfl rfl rfl rfl rfl
  · have aHeld := (arrivalsOf_mem found).1
    refine Calm.trans (t := s.closedArrivals a)
      (Calm.quiet (closedArrivals_quiet s a) (fun b mem waits => ?_) rfl) ?_
    · have held := (closedArrivals_quiet s a).calm b mem waits
      obtain ⟨b₀, _, is⟩ := List.mem_map.mp mem
      have differ : b.id ≠ a.id := by
        intro same
        by_cases its : (b₀.id == a.id) = true
        · rw [ite_eq_left its] at is
          rw [← is] at waits
          cases waits
        · rw [ite_eq_right its] at is
          rw [is] at its
          exact its (by simp [same])
      refine filter_reads_map _ _ b (fun r => by split <;> rfl) fun r rMem reads => ?_
      refine ite_eq_right fun its => ?_
      simp only [Bool.and_eq_true] at its
      exact differ (h.readOnce b held a aHeld r.id (by simpa [Arrivals.reads, List.contains_iff_mem] using reads)
        (by simpa [Arrivals.reads, List.contains_iff_mem] using its.1))
    · exact Calm.quiet (letEach_quiet _ _) (fun b mem waits => by rw [letEach_rows]) (letEach_startedKeys _ _)

theorem Unmoved.same {s t : FlowDriverState} (a : Arrivals) (rows : t.emittedRows = s.emittedRows) (gave : t.gave = s.gave)
    (given : t.emittedGiven = s.emittedGiven) (done : t.done = s.done) (started : t.startedKeys = s.startedKeys) :
    Unmoved s t a :=
  ⟨by rw [rows], fun _ _ => by simp [FlowDriverState.rowsGiven, FlowDriverState.isDone, given, done, started],
    ⟨[], by rw [gave, List.append_nil], nofun⟩⟩

/-- A read of an `Arrivals` that gives an item or ends it changes, of the other `Arrivals`, nothing a
read of them decides by: it takes rows only from the `EmittedRows` that it reads, which no other
reads. -/
theorem Calm.taken {s : FlowDriverState} (h : ArrivalsAgree s) {a : Arrivals} (held : a ∈ s.arrivalsMade)
    (change : Arrivals → Arrivals) (calmed : ∀ b, (change b).waiting = false) (f : EmittedRows → EmittedRows)
    (ids : ∀ r, (f r).id = r.id) (kept : ∀ r, a.reads r = false → f r = r) (records : List ArrivalRow) :
    Calm s { s with
      arrivalsMade := s.arrivalsMade.map fun b => if b.id == a.id then change b else b
      emittedRows := s.emittedRows.map f
      arrivalRows := records } := by
  intro b mem waits
  obtain ⟨b₀, held₀, is⟩ := List.mem_map.mp mem
  have differ : ¬(b₀.id == a.id) = true := by
    intro its
    rw [ite_eq_left its] at is
    rw [← is, calmed] at waits
    cases waits
  rw [ite_eq_right differ] at is
  subst is
  refine ⟨b₀, held₀, waits, rfl, ⟨?_, fun _ _ => ⟨rfl, rfl, rfl⟩, ⟨[], by simp, nofun⟩⟩⟩
  show (s.emittedRows.map f).filter b₀.reads = s.emittedRows.filter b₀.reads
  refine filter_reads_map _ f b₀ ids fun r _ reads => kept r ?_
  cases aReads : a.reads r
  · rfl
  · have same := h.readOnce b₀ held₀ a held r.id (by simpa [Arrivals.reads, List.contains_iff_mem] using reads)
      (by simpa [Arrivals.reads, List.contains_iff_mem] using aReads)
    exact absurd (by simp [same]) differ

theorem Calm.takeItem {s : FlowDriverState} (h : ArrivalsAgree s) {a : Arrivals} (held : a ∈ s.arrivalsMade)
    (env : ArrivalsEnv) (item : ArrivalItem) (follows : Bool) : Calm s (s.takeItem env a item follows) :=
  Calm.taken h held (fun b => { b with taken := b.taken ++ [item], follows := follows, waiting := false }) (fun _ => rfl)
    _ (fun r => by split; exact next_id _ _ _; rfl) (fun r unread => by rw [ite_eq_right (by simp [unread])]) _

theorem Calm.endArrivals {s : FlowDriverState} (h : ArrivalsAgree s) {a : Arrivals} (held : a ∈ s.arrivalsMade)
    (follows : Bool) : Calm s (s.endArrivals a follows) :=
  Calm.taken h held (fun b => { b with state := .ended, follows := follows, waiting := false }) (fun _ => rfl)
    _ (fun r => by split; exact next_id _ _ _; rfl) (fun r unread => by rw [ite_eq_right (by simp [unread])]) s.arrivalRows

/-- The run's word that it knows outcomes wakes each `Arrivals` that waits with one of them as a
source, and changes, of the others, nothing a read of them decides by: the outcomes it gives are
none of their items. -/
theorem Calm.decided (s : FlowDriverState) (handles : List Nat) (known : List (Key × Nat)) :
    Calm s (s.decided handles known) := by
  intro b mem waits
  obtain ⟨b₀, held, rfl⟩ := List.mem_map.mp mem
  by_cases woken : (b₀.waiting && known.any fun o => b₀.sources.contains (.outcome o.1 o.2)) = true
  · rw [ite_eq_left woken] at waits; cases waits
  · rw [ite_eq_right woken] at waits ⊢
    refine ⟨b₀, held, waits, rfl, ⟨rfl, fun _ _ => ⟨rfl, rfl, rfl⟩, ⟨s.freshOutcomes known, rfl, fun item mem => ?_⟩⟩⟩
    obtain ⟨inMap, _⟩ := List.mem_filter.mp mem
    obtain ⟨o, oMem, rfl⟩ := List.mem_map.mp inMap
    cases has : b₀.sources.contains (.outcome o.1 o.2)
    · exact has
    · exact absurd (by simp only [waits, Bool.true_and, List.any_eq_true]; exact ⟨o, oMem, has⟩) woken

/-- A raise of the questions given wakes each `Arrivals` that waits with a source of the task, and
leaves every other one as it was. -/
theorem Calm.raiseAsks (s : FlowDriverState) (key : Key) (count : Nat) : Calm s (s.raiseAsks key count) := by
  by_cases fewer : count ≤ s.asksGivenOf key
  · have same : s.raiseAsks key count = s := by simp [FlowDriverState.raiseAsks, fewer]
    rw [same]
    exact Calm.still (Quiet.refl s) rfl rfl
  · intro b mem waits
    have madeIs : (s.raiseAsks key count).arrivalsMade = s.wake key := by
      simp only [FlowDriverState.raiseAsks, fewer, ↓reduceIte]
    have gaveIs : (s.raiseAsks key count).gave = s.gave ++ askItems key (s.asksGivenOf key) (count - s.asksGivenOf key) := by
      simp only [FlowDriverState.raiseAsks, fewer, ↓reduceIte]
    rw [madeIs] at mem
    obtain ⟨held, unsourced⟩ := wake_calm s key mem waits
    refine ⟨b, held, waits, rfl, ⟨rfl, fun _ _ => ⟨rfl, rfl, rfl⟩, ⟨_, gaveIs, fun item itemMem => ?_⟩⟩⟩
    obtain ⟨n, _, rfl⟩ := List.mem_map.mp itemMem
    exact unsourced

theorem Calm.asked (s : FlowDriverState) (key : Key) : Calm s (s.asked key).1 := by
  rw [asked_eq]
  split
  · exact AsksOnly.calm rfl
  · exact (Calm.raiseAsks s key _).trans (AsksOnly.calm rfl)

/-- A give of deadlines wakes each `Arrivals` that waits with one of them as a source, and leaves every
other one as it was. -/
theorem Calm.due (s : FlowDriverState) (ds : List Deadline) (reading : Option Time) : Calm s (s.due ds reading) := by
  intro b mem waits
  obtain ⟨b₀, held, rfl⟩ := List.mem_map.mp mem
  by_cases woken : (b₀.waiting && ds.any fun d => b₀.sources.contains d.source) = true
  · rw [ite_eq_left woken] at waits; cases waits
  · rw [ite_eq_right woken] at waits ⊢
    refine ⟨b₀, held, waits, rfl, ⟨rfl, fun _ _ => ⟨rfl, rfl, rfl⟩, ⟨ds.map (·.item), rfl, fun item mem => ?_⟩⟩⟩
    obtain ⟨d, dMem, rfl⟩ := List.mem_map.mp mem
    cases has : b₀.sources.contains d.source
    · simpa [FlowDriverState.itemOf, Deadline.item, deadlineItem, Deadline.source] using has
    · exact absurd (by simp only [waits, Bool.true_and, List.any_eq_true]; exact ⟨d, dMem, has⟩) woken

/-- A deadline flow code makes wakes no `Arrivals` and leaves each as it was. -/
theorem Calm.deadline (s : FlowDriverState) (call : FlowCallPath) (time : Time) (fresh : Bool) :
    Calm s (s.deadline call time fresh).1 := by
  have only := (deadline_only s call time fresh).1
  have rows : (s.deadline call time fresh).1.emittedRows = s.emittedRows := by rw [only]
  have started : (s.deadline call time fresh).1.startedKeys = s.startedKeys := by rw [only]
  exact Calm.still (deadline_quiet s call time fresh) rows started

/-- Each `Arrivals` that waits has what one that waits has (`waitsFor`). -/
def WaitsDecided (s : FlowDriverState) : Prop :=
  ∀ a ∈ s.arrivalsMade, a.waiting = true → s.waitsFor a = true

theorem WaitsDecided.calm {s t : FlowDriverState} (h : WaitsDecided s) (calm : Calm s t) : WaitsDecided t := by
  intro b mem waits
  obtain ⟨a, held, aWaits, core, moved⟩ := calm b mem waits
  rw [moved.waitsFor core]
  exact h a held aWaits

/-- A read that waits leaves the `Arrivals` it reads with what one that waits has. -/
theorem WaitsDecided.waitOn {s : FlowDriverState} (h : WaitsDecided s) (agree : ArrivalsAgree s) {a : Arrivals}
    (held : a ∈ s.arrivalsMade) (follows : Bool) (decided : s.waitsFor { a with follows := follows, waiting := true } = true) :
    WaitsDecided (s.setArrivals a.id fun b => { b with follows := follows, waiting := true }) := by
  intro b mem waits
  have moved : ∀ c, Unmoved s (s.setArrivals a.id fun b => { b with follows := follows, waiting := true }) c :=
    fun c => Unmoved.same c rfl rfl rfl rfl rfl
  obtain ⟨b₀, held₀, is⟩ := List.mem_map.mp mem
  rw [(moved b).waitsFor rfl]
  by_cases its : (b₀.id == a.id) = true
  · rw [ite_eq_left its] at is
    have same := agree.same_id held₀ held (beq_iff_eq.mp its)
    subst same
    subst is
    exact decided
  · rw [ite_eq_right its] at is
    subst is
    exact h b₀ held₀ waits

theorem liveGoes_refollow (s : FlowDriverState) (a : Arrivals) (follows waiting : Bool) :
    s.liveGoes { a with follows := follows, waiting := waiting } = s.liveGoes a := rfl

/-- A read of an `Arrivals` keeps each that waits with what one that waits has: the one it reads waits
only for the record's item, the next of one of its sources, of a task that did not start and gave no
result, or when no item given is the next of one of its sources and not every source ended. -/
theorem WaitsDecided.nextArrival {s : FlowDriverState} (h : WaitsDecided s) (agree : ArrivalsAgree s) (env : ArrivalsEnv)
    (call : FlowCallPath) (id : Nat) : WaitsDecided (s.nextArrival env call id).1 := by
  rcases nextArrival_cases s env call id with ⟨eq, _⟩ | ⟨a, found, _, _, ⟨item, _, _, _, _, eq⟩ | ⟨follows, onlyTrue, _, eq⟩
      | ⟨follows, item, at_, offers, unrecorded, unlost, eq⟩⟩
  · rw [eq]; exact h
  · rw [eq]; exact h.calm (Calm.takeItem agree (arrivalsOf_mem found).1 env item true)
  · have held := (arrivalsOf_mem found).1
    rw [eq]
    rcases liveNext_cases s env a follows with ⟨item, _, eq'⟩ | ⟨_, _, eq'⟩ | ⟨none, notOver, eq'⟩ <;> rw [eq']
    · exact h.calm (Calm.takeItem agree held env item false)
    · exact h.calm (Calm.endArrivals agree held follows)
    · refine h.waitOn agree held follows ?_
      have record : recordItem { a with follows := follows, waiting := true } = Option.none := by
        unfold recordItem
        cases follows with
        | false => rfl
        | true => exact (onlyTrue rfl).2
      unfold waitsFor
      rw [record, liveGoes_refollow]
      unfold liveGoes
      have unoffered : s.gave.any (s.offers a) = false :=
        List.any_eq_false.mpr fun item mem offers => by simpa [offers] using List.find?_eq_none.mp none item mem
      rw [unoffered, notOver]
      rfl
  · have held := (arrivalsOf_mem found).1
    rw [eq, setArrivals_waits agree found]
    refine h.waitOn agree held a.follows ?_
    have record : recordItem { a with follows := a.follows, waiting := true } = some item := by
      simp [recordItem, follows, at_]
    unfold waitsFor
    rw [record]
    show (s.offers a item && !s.recordDecided item) = true
    rw [offers, recordDecided_unlost unrecorded unlost]
    rfl

theorem create_rows (s : FlowDriverState) (parent : Option FlowCallPath) : (s.create parent).1.emittedRows = s.emittedRows := by
  cases parent <;> rfl

theorem add_rows (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) (cancellable : Bool) :
    (s.add call key cancellable).emittedRows = s.emittedRows := by
  unfold FlowDriverState.add
  rw [enqueue_rows]
  unfold FlowDriverState.created
  cases call with
  | none => rfl
  | some path => dsimp only; split <;> rfl

theorem wait_rows (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) :
    (s.wait call key).1.emittedRows = s.emittedRows := by
  unfold FlowDriverState.wait
  split
  · exact (ownWaited_rows s call key).1
  · dsimp only
    rw [enqueue_rows]
    unfold FlowDriverState.waiting
    cases call <;> exact (ownWaited_rows s _ key).1

theorem waited_rows (s : FlowDriverState) (call : Option FlowCallPath) (stop : Stop) (past : Bool) :
    (s.waited call stop past).1.emittedRows = s.emittedRows := by
  unfold FlowDriverState.waited
  cases call with
  | none => rfl
  | some path => dsimp only; split <;> rfl

theorem followUp_rows (replay : List (Key × Nat)) (s : FlowDriverState) (result : FlowResult) :
    (followUp replay s result).emittedRows = s.emittedRows := by
  unfold FlowDriverState.followUp
  split <;> rfl

theorem emitted_rows (s : FlowDriverState) (key : Key) : (s.emitted key).emittedRows = s.emittedRows := by
  unfold FlowDriverState.emitted
  split <;> rfl

/-- In every record the driver reaches, each `Arrivals` that waits has what one that waits has
(`waitsFor`): the driver wakes it (`wake`) at each give of an item of a task it has a source of and
at the run's word that such a task started, and a source added to it wakes it, so nothing that would
let its read go on changes while it waits. -/
theorem Reachable.waits_decided {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    WaitsDecided s := by
  induction h with
  | start => exact nofun
  | createTop _ ih => exact ih.calm (Calm.still (create_quiet _ _) (create_rows _ _) (create_startedKeys _ _))
  | create up _ _ ih => exact ih.calm (Calm.still (create_quiet _ _) (create_rows _ _) (create_startedKeys _ _))
  | add call key cancellable _ ih =>
    exact ih.calm (Calm.still (add_quiet _ _ _ _) (add_rows _ _ _ _) (add_startedKeys _ _ _ _))
  | wait call key _ ih => exact ih.calm (Calm.still (wait_quiet _ _ _) (wait_rows _ _ _) (wait_startedKeys _ _ _))
  | waited call stop past _ ih =>
    exact ih.calm (Calm.still (waited_quiet _ _ _ _) (waited_rows _ _ _ _) (waited_startedKeys _ _ _ _))
  | @followUp s result _ ih =>
    obtain ⟨t, quiet, eq⟩ := followUp_kept replay s result
    have rows : t.emittedRows = s.emittedRows := by
      have := followUp_rows replay s result
      rw [eq] at this
      exact this
    have started : t.startedKeys = s.startedKeys := by
      have := followUp_startedKeys replay s result
      rw [eq] at this
      exact this
    rw [eq]
    exact ih.calm ((Calm.still quiet rows started).trans (Calm.raiseAsks t _ _))
  | give reached ih => exact ih.calm (Calm.give reached.arrivalsHold.agree.readsCalm)
  | cancelled call reached ih => exact ih.calm (Calm.cancelled reached.arrivalsHold.agree.readsCalm call)
  | ended call how reached ih => exact ih.calm (Calm.ended reached.arrivalsHold call how)
  | attach _ ih => exact ih.calm (Calm.still (attach_quiet _) rfl rfl)
  | closeStuck ready reached ih => exact ih.calm (Calm.closeStuck reached.arrivalsHold.agree.readsCalm ready)
  | endStuck ready reached ih => exact ih.calm (Calm.endStuck reached.arrivalsHold ready)
  | cancelRest reached ih => exact ih.calm (Calm.cancelRest reached.arrivalsHold.agree.readsCalm)
  | closeRest reached ih => exact ih.calm (Calm.closeEach reached.arrivalsHold _)
  | emitted key _ ih => exact ih.calm (Calm.still (emitted_quiet _ _) (emitted_rows _ _) (emitted_startedKeys _ _))
  | iterate call key reached ih => exact ih.calm (Calm.iterate reached.arrivalsHold.agree call key)
  | nextRow call id _ ih => exact ih.calm (Calm.nextRow call id)
  | closeRows id reached ih => exact ih.calm (Calm.closeRows reached.arrivalsHold id)
  | arrivals call oracle marks sources _ ih => exact ih.calm (Calm.arrivals _ call oracle marks sources)
  | addSource id source _ ih => exact ih.calm (Calm.addSource _ id source)
  | nextArrival env call id reached ih => exact ih.nextArrival reached.arrivalsHold.agree env call id
  | closeArrivals id reached ih => exact ih.calm (Calm.closeArrivals reached.arrivalsHold.agree id)
  | started key _ ih => exact ih.calm (Calm.started _ key)
  | asked key _ ih => exact ih.calm (Calm.asked _ key)
  | iterateAsks call key _ ih => exact ih.calm (AsksOnly.calm (iterateAsks_only _ call key))
  | nextAsk call id _ ih => exact ih.calm (AsksOnly.calm (nextAsk_only _ call id))
  | closeAsks id _ ih => exact ih.calm (AsksOnly.calm (closeAsks_only _ id))
  | answer key number _ ih => exact ih.calm (AsksOnly.calm (answer_only _ key number))
  | awaitOutcome call handle key known _ ih => exact ih.calm (OutcomesOnly.calm (awaitOutcome_only _ call handle key known))
  | decided handles known _ ih => exact ih.calm (Calm.decided _ handles known)
  | deadline call time fresh _ ih => exact ih.calm (Calm.deadline _ call time fresh)
  | tick now _ ih => exact ih.calm (Calm.due _ _ _)
  | dueRecorded _ ih => exact ih.calm (Calm.due _ _ _)

/-- In every record the driver reaches, an `Arrivals` that waits is not one whose next read would
not wait (`goesOn`): the driver wakes it as soon as it can take an item or must leave its record. -/
theorem Reachable.waiting_woken {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    ∀ a ∈ s.arrivalsMade, a.waiting = true → s.goesOn a = false :=
  fun a mem waits => waitsFor_goesOn (h.waits_decided a mem waits)

end FlowDriverState

/-- info: 'Contraagent.FlowDriverState.goesOn_not_waits' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.goesOn_not_waits

/-- info: 'Contraagent.FlowDriverState.Reachable.waiting_woken' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.waiting_woken

end Contraagent
