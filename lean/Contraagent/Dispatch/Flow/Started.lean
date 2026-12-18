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
give of an item of a task it has as a source, the give of an outcome it has as a source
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

theorem add_startedKeys (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) (cancelUnawaited : Bool) :
    (s.add call key cancelUnawaited).startedKeys = s.startedKeys := by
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
  have item : ∀ (t : FlowDriverState) (key : Key) (what : KeptItem), (t.giveItem key what).startedKeys = t.startedKeys :=
    fun t key what => by cases what <;> rfl
  rcases give_cases s with ⟨key, what, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨result, what, _, _, _, eq⟩ | ⟨result, _, _, _, eq⟩
    <;> rw [eq]
  all_goals first | rfl | exact item _ _ _ | exact (got _ _).trans taken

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

theorem keep_startedKeys (s : FlowDriverState) (key : Key) (what : KeptItem) :
    (s.keep key what).startedKeys = s.startedKeys := by
  unfold FlowDriverState.keep
  split <;> rfl

theorem emitted_startedKeys (s : FlowDriverState) (key : Key) : (s.emitted key).startedKeys = s.startedKeys :=
  keep_startedKeys s key .row

theorem read_startedKeys (s : FlowDriverState) (call : FlowCallPath) (key : Key) :
    (s.read call key).1.startedKeys = s.startedKeys := by
  unfold FlowDriverState.read
  dsimp only
  rw [enqueue_startedKeys]
  exact ownWaited_startedKeys s (some call) key

theorem nextItem_startedKeys (s : FlowDriverState) (call : FlowCallPath) (id : Nat) :
    (s.nextItem call id).1.startedKeys = s.startedKeys := by
  rcases nextItem_cases s call id with eq | eq <;> rw [eq]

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
  obtain ⟨_, _, eq⟩ := nextArrival_advanced s env call id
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
a deadline, of a deadline `a` has as a source; a row, a result or a question, of a task `a` has as a
source. -/
def itemOf (s : FlowDriverState) (a : Arrivals) (item : ArrivalItem) : Bool :=
  match item.notice with
  | some place => a.sources.contains (.outcome item.key place)
  | none =>
    match item.deadline with
    | some d => a.sources.contains (.deadline d.1 d.2)
    | none => s.sourceOf a item.key

/-- `t` leaves of the `Arrivals` `a` what a read of it decides by: of each task it has as a source,
how many rows and questions were given, whether its result was given, and whether the run told the
driver it started; the items given, with items that are none of its own after them (`itemOf`); and of
each task it has as a source, its rows and its questions given, in their order (`itemsOf`). -/
structure Unmoved (s t : FlowDriverState) (a : Arrivals) : Prop where
  given : ∀ key, s.sourceOf a key = true →
    t.rowsGiven key = s.rowsGiven key ∧ t.asksGivenOf key = s.asksGivenOf key ∧ t.isDone key = s.isDone key
      ∧ t.startedKeys.contains key = s.startedKeys.contains key
  gave : ∃ more, t.gave = s.gave ++ more ∧ ∀ item ∈ more, s.itemOf a item = false
  items : ∀ key, s.sourceOf a key = true → t.itemsOf key = s.itemsOf key

theorem all_eq_of_mem {α : Type} {l : List α} {f g : α → Bool} (same : ∀ x ∈ l, f x = g x) : l.all f = l.all g := by
  induction l with
  | nil => rfl
  | cons x xs ih => rw [List.all_cons, List.all_cons, same x List.mem_cons_self, ih fun y mem => same y (List.mem_cons_of_mem _ mem)]

/-- Whether a task is a source of an `Arrivals` depends on what a call keeps of it. -/
theorem sourceOf_core {s t : FlowDriverState} {a b : Arrivals} (same : a.core = b.core) (key : Key) :
    t.sourceOf b key = s.sourceOf a key := by
  obtain ⟨_, _, _, sources, _⟩ := core_eq same
  exact sourceOf_same sources.symm key

/-- So does whether an item is the next of one of its sources, in a record that leaves what a read of
it decides by (`Unmoved`). -/
theorem offers_core {s t : FlowDriverState} {a b : Arrivals} (same : a.core = b.core) (h : Unmoved s t a)
    (item : ArrivalItem) : t.offers b item = s.offers a item := by
  obtain ⟨_, _, _, sources, taken, _⟩ := core_eq same
  have readOf : b.readOf = a.readOf := funext fun key => by simp only [Arrivals.readOf, taken]
  unfold FlowDriverState.offers
  rw [← sources, ← taken, readOf]
  cases has : a.sources.contains item.source
  · simp
  · cases source : item.source with
    | task key =>
      have its : s.sourceOf a key = true := by
        rw [source] at has
        simpa [FlowDriverState.sourceOf, List.contains_iff_mem] using has
      obtain ⟨rows, asks, _⟩ := h.given key its
      simp only [h.items key its, rows, asks]
    | outcome _ _ => rfl
    | deadline _ _ => rfl

theorem offers_sourceOf {s : FlowDriverState} {a : Arrivals} {item : ArrivalItem} (offers : s.offers a item = true)
    (notice : item.notice = none) (deadline : item.deadline = none) : s.sourceOf a item.key = true := by
  obtain ⟨_, source, _⟩ := offers_cases offers
  rw [source_task notice deadline] at source
  simp [FlowDriverState.sourceOf, source]

/-- An item that is the next of a source of `a` is an item of a source of `a`. -/
theorem offers_itemOf {s : FlowDriverState} {a : Arrivals} {item : ArrivalItem} (offers : s.offers a item = true) :
    s.itemOf a item = true := by
  obtain ⟨_, source, _⟩ := offers_cases offers
  unfold itemOf
  cases notice : item.notice with
  | none =>
    cases deadline : item.deadline with
    | none => exact offers_sourceOf offers notice deadline
    | some d =>
      unfold ArrivalItem.source at source
      rw [notice, deadline] at source
      simpa [List.contains_iff_mem] using source
  | some place =>
    rw [source_outcome notice] at source
    simpa [List.contains_iff_mem] using source

theorem Unmoved.itemOf {s t : FlowDriverState} {a b : Arrivals} (same : a.core = b.core)
    (item : ArrivalItem) : t.itemOf b item = s.itemOf a item := by
  obtain ⟨_, _, _, sources, _⟩ := core_eq same
  unfold FlowDriverState.itemOf
  cases item.notice with
  | some place => rw [sources]
  | none =>
    cases item.deadline with
    | some d => dsimp only; rw [sources]
    | none => exact sourceOf_core same _

/-- An item of a source of `a` was given after `t` as it was after `s`. -/
theorem Unmoved.contains {s t : FlowDriverState} {a : Arrivals} (h : Unmoved s t a) {item : ArrivalItem}
    (its : s.itemOf a item = true) : t.gave.contains item = s.gave.contains item := by
  obtain ⟨more, gave, other⟩ := h.gave
  rw [gave]
  have notMore : item ∉ more := fun mem => by rw [other item mem] at its; cases its
  simp [notMore]

theorem Unmoved.sourceOver {s t : FlowDriverState} {a b : Arrivals} (_h : Unmoved s t a) (same : a.core = b.core)
    {source : ArrivalSource} (_mem : source ∈ a.sources) : t.sourceOver b source = s.sourceOver a source := by
  obtain ⟨_, _, _, _, taken, _⟩ := core_eq same
  cases source <;> simp [FlowDriverState.sourceOver, taken]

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
    have : t.offers b = s.offers a := funext (offers_core same h)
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
    rw [offers_core same h]
    cases offers : s.offers a item
    · rfl
    · unfold recordDecided
      by_cases point : (item.notice.isSome || item.deadline.isSome) = true
      · rw [ite_eq_left point, ite_eq_left point, h.contains (offers_itemOf offers)]
      · rw [ite_eq_right point, ite_eq_right point]
        simp only [Bool.or_eq_true, not_or, Bool.not_eq_true, Option.isSome_eq_false_iff, Option.isNone_iff_eq_none]
          at point
        obtain ⟨rows, _, done, started⟩ := h.given item.key (offers_sourceOf offers point.1 point.2)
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
  refine ⟨fun key source => ?_, ?_, fun key source => ?_⟩
  · have source' : t.sourceOf b key = true := by rw [sourceOf_core same]; exact source
    obtain ⟨r₁, q₁, d₁, s₁⟩ := first.given key source
    obtain ⟨r₂, q₂, d₂, s₂⟩ := second.given key source'
    exact ⟨r₂.trans r₁, q₂.trans q₁, d₂.trans d₁, s₂.trans s₁⟩
  · obtain ⟨m₁, g₁, o₁⟩ := first.gave
    obtain ⟨m₂, g₂, o₂⟩ := second.gave
    refine ⟨m₁ ++ m₂, by rw [g₂, g₁, List.append_assoc], fun item mem => ?_⟩
    rcases List.mem_append.mp mem with old | new
    · exact o₁ item old
    · rw [← Unmoved.itemOf same]; exact o₂ item new
  · have source' : t.sourceOf b key = true := by rw [sourceOf_core same]; exact source
    exact (second.items key source').trans (first.items key source)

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

/-- A call that changes nothing a read of an `Arrivals` decides by: the items given, the rows, the
questions and the results given, and the keys started. -/
theorem Unmoved.same {s t : FlowDriverState} (a : Arrivals) (gave : t.gave = s.gave)
    (given : t.emittedGiven = s.emittedGiven) (done : t.done = s.done) (started : t.startedKeys = s.startedKeys)
    (asked : t.asksGiven = s.asksGiven) : Unmoved s t a :=
  ⟨fun _ _ => by simp [FlowDriverState.rowsGiven, FlowDriverState.asksGivenOf, FlowDriverState.isDone, given, done,
      started, asked],
    ⟨[], by rw [gave, List.append_nil], nofun⟩, fun _ _ => by simp only [FlowDriverState.itemsOf, gave]⟩

/-- A call that leaves each `Arrivals` that waits after it as it was, the items given, the rows and
the questions given, the results given and the keys started is calm. -/
theorem Calm.of {s t : FlowDriverState} (calm : ∀ b ∈ t.arrivalsMade, b.waiting = true → b ∈ s.arrivalsMade)
    (gave : t.gave = s.gave) (given : t.emittedGiven = s.emittedGiven) (done : t.done = s.done)
    (started : t.startedKeys = s.startedKeys) (asked : t.asksGiven = s.asksGiven) : Calm s t :=
  fun b mem waits => ⟨b, calm b mem waits, waits, rfl, Unmoved.same b gave given done started asked⟩

/-- A call that is quiet and adds no key started is calm. -/
theorem Calm.quiet {s t : FlowDriverState} (quiet : Quiet s t) (started : t.startedKeys = s.startedKeys) : Calm s t :=
  Calm.of quiet.calm quiet.sameGave quiet.given quiet.sameDone started quiet.asked

/-- A call about the questions the poll took wakes no `Arrivals` and leaves each as it was. -/
theorem AsksOnly.calm {s t : FlowDriverState} (only : AsksOnly s t) : Calm s t :=
  Calm.quiet only.quiet (by rw [only])

/-- A wait for an outcome wakes no `Arrivals` and leaves each as it was. -/
theorem OutcomesOnly.calm {s t : FlowDriverState} (only : OutcomesOnly s t) : Calm s t :=
  Calm.quiet only.quiet (by rw [only])

/-! ## The calls that leave each `Arrivals` that waits as it was -/

theorem Calm.cancelled (s : FlowDriverState) (call : FlowCallPath) : Calm s (s.cancelled call) :=
  Calm.quiet (cancelled_quiet s call) rfl

theorem Calm.closeStuck (s : FlowDriverState) (ready : Bool) : Calm s (s.closeStuck ready).1 :=
  Calm.quiet (stuck_quiet s ready) (closeStuck_startedKeys s ready)

theorem Calm.cancelRest (s : FlowDriverState) : Calm s s.cancelRest :=
  Calm.quiet (cancelRest_quiet s) rfl

/-- The end of a flow call closes its `Arrivals`, which wait no more, and its readers. -/
theorem Calm.endCall (s : FlowDriverState) (call : FlowCallPath) (state : FlowCallState) :
    Calm s (s.endCall call state) :=
  Calm.quiet (endCall_quiet s call state) (endCall_startedKeys s call state)

theorem Calm.closeEach (s : FlowDriverState) (paths : List FlowCallPath) :
    Calm s (paths.foldl (fun s path => s.endCall path .closed) s) :=
  Calm.quiet (closeEach_quiet s paths) (closeEach_startedKeys s paths)

theorem Calm.ended (s : FlowDriverState) (call : FlowCallPath) (how : TaskEnd) : Calm s (s.ended call how).1 :=
  Calm.quiet (ended_quiet s call how) (ended_startedKeys s call how)

theorem Calm.endStuck (s : FlowDriverState) (ready : Bool) : Calm s (s.endStuck ready) :=
  Calm.quiet (endStuck_quiet s ready) (endStuck_startedKeys s ready)

theorem Calm.read (s : FlowDriverState) (call : FlowCallPath) (key : Key) : Calm s (s.read call key).1 :=
  Calm.quiet (read_quiet s call key) (read_startedKeys s call key)

theorem Calm.nextItem (s : FlowDriverState) (call : FlowCallPath) (id : Nat) : Calm s (s.nextItem call id).1 :=
  Calm.quiet (nextItem_quiet s call id) (nextItem_startedKeys s call id)

theorem Calm.keep (s : FlowDriverState) (key : Key) (what : KeptItem) : Calm s (s.keep key what) :=
  Calm.quiet (keep_quiet s key what) (keep_startedKeys s key what)

/-- A give of a row wakes each `Arrivals` that waits with the row's task as a source, and changes, of
the others, nothing a read of them decides by. -/
theorem Calm.giveRow (s : FlowDriverState) (key : Key) : Calm s (s.giveRow key) := by
  intro b mem waits
  obtain ⟨held, unsourced⟩ := wake_calm s key mem waits
  refine ⟨b, held, waits, rfl, ⟨fun other source => ?_, ⟨[{ key := key, row := some (s.rowsGiven key) }], rfl, ?_⟩,
    fun other source => ?_⟩⟩
  · have differ : other ≠ key := fun same => by rw [same, unsourced] at source; cases source
    exact ⟨by rw [rowsGiven_giveRow, ite_eq_right differ], rfl, rfl, rfl⟩
  · intro item itemMem
    simp only [List.mem_singleton] at itemMem
    rw [itemMem]
    exact unsourced
  · have differ : other ≠ key := fun same => by rw [same, unsourced] at source; cases source
    rw [itemsOf_one (s := s) (t := s.giveRow key) (item := { key := key, row := some (s.rowsGiven key) }) rfl rfl other]
    exact ite_eq_right differ

/-- So does a give of a question. -/
theorem Calm.giveAsk (s : FlowDriverState) (key : Key) : Calm s (s.giveAsk key) := by
  intro b mem waits
  obtain ⟨held, unsourced⟩ := wake_calm s key mem waits
  refine ⟨b, held, waits, rfl, ⟨fun other source => ?_, ⟨[askItem key (s.asksGivenOf key)], rfl, ?_⟩,
    fun other source => ?_⟩⟩
  · have differ : other ≠ key := fun same => by rw [same, unsourced] at source; cases source
    exact ⟨rfl, by rw [asksGivenOf_giveAsk, ite_eq_right differ], rfl, rfl⟩
  · intro item itemMem
    simp only [List.mem_singleton] at itemMem
    rw [itemMem]
    exact unsourced
  · have differ : other ≠ key := fun same => by rw [same, unsourced] at source; cases source
    rw [itemsOf_one (s := s) (t := s.giveAsk key) (item := askItem key (s.asksGivenOf key)) rfl rfl other]
    exact ite_eq_right differ

theorem Calm.giveItem (s : FlowDriverState) (key : Key) (what : KeptItem) : Calm s (s.giveItem key what) := by
  cases what
  · exact Calm.giveRow s key
  · exact Calm.giveAsk s key

theorem Calm.got (s : FlowDriverState) (result : FlowResult) : Calm s (s.got result) := by
  unfold FlowDriverState.got
  split
  · exact Calm.of (fun _ mem _ => mem) rfl rfl rfl rfl rfl
  · intro b mem waits
    obtain ⟨held, unsourced⟩ := wake_calm s result.key mem waits
    refine ⟨b, held, waits, rfl, ⟨fun other source => ?_, ⟨[{ key := result.key }], rfl, ?_⟩,
      fun other _ => itemsOf_of_none (more := [{ key := result.key }]) rfl
        (fun item mem => by simp only [List.mem_singleton] at mem; subst mem; exact ⟨rfl, rfl⟩) other⟩⟩
    · have differ : other ≠ result.key := fun same => by rw [same, unsourced] at source; cases source
      refine ⟨rfl, rfl, ?_, rfl⟩
      show (s.done.filter (·.key != result.key) ++ [result]).any (·.key == other) = s.isDone other
      rw [any_done_got]
      simp [FlowDriverState.isDone, differ]
    · intro item itemMem
      simp only [List.mem_singleton] at itemMem
      rw [itemMem]
      exact unsourced

theorem Calm.give (s : FlowDriverState) : Calm s s.give.1 := by
  rcases give_cases s with ⟨key, what, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨result, what, _, _, _, eq⟩ | ⟨result, _, _, _, eq⟩
    <;> rw [eq]
  · exact Calm.trans (s := s) (t := { s with kept := rest })
      (Calm.of (fun _ mem _ => mem) rfl rfl rfl rfl rfl) (Calm.giveItem _ key what)
  · exact Calm.of (fun _ mem _ => mem) rfl rfl rfl rfl rfl
  · exact Calm.giveItem s result.key what
  · have taken : Calm s s.takeNext := by
      unfold FlowDriverState.takeNext
      split <;> exact Calm.of (fun _ mem _ => mem) rfl rfl rfl rfl rfl
    exact taken.trans (Calm.got _ result)

/-- The run's word that a task started wakes each `Arrivals` that waits with the task as a source,
and changes, of the others, nothing a read of them decides by. -/
theorem Calm.started (s : FlowDriverState) (key : Key) : Calm s (s.started key) := by
  intro b mem waits
  obtain ⟨held, unsourced⟩ := wake_calm s key mem waits
  refine ⟨b, held, waits, rfl, ⟨fun other source => ⟨rfl, rfl, rfl, ?_⟩, ⟨[], by simp [FlowDriverState.started], nofun⟩,
    fun _ _ => rfl⟩⟩
  have differ : other ≠ key := fun same => by rw [same, unsourced] at source; cases source
  show (if s.startedKeys.contains key then s.startedKeys else s.startedKeys ++ [key]).contains other
    = s.startedKeys.contains other
  split
  · rfl
  · simp [differ]

theorem Calm.addSource (s : FlowDriverState) (id : Nat) (source : ArrivalSource) : Calm s (s.addSource id source) := by
  rcases addSource_cases s id source with eq | ⟨a, key, _, _, _, _, ⟨_, eq⟩ | ⟨_, eq⟩⟩ <;> rw [eq]
  · exact Calm.of (fun _ mem _ => mem) rfl rfl rfl rfl rfl
  rotate_left
  · refine Calm.of (fun b mem waits => ?_) rfl rfl rfl rfl rfl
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
    have started : ((u.ownWaited (some a.call) key).enqueue key).startedKeys = s.startedKeys := by
      rw [enqueue_startedKeys, ownWaited_startedKeys]
      rfl
    refine Calm.of (fun b mem waits => ?_) later.sameGave later.given later.sameDone started later.asked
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
  | nil => exact Calm.of (fun _ mem _ => mem) rfl rfl rfl rfl rfl
  | cons source rest ih => exact (Calm.addSource s id source).trans (ih _)

theorem Calm.arrivals (s : FlowDriverState) (call : FlowCallPath) (oracle : List ArrivalItem) (marks : List (Option ArrivalMark))
    (sources : List ArrivalSource) : Calm s (s.arrivals call oracle marks sources).1 := by
  rcases arrivals_cases s call oracle marks sources with ⟨eq, _⟩ | ⟨found, _, eq⟩ <;> rw [eq]
  · exact Calm.of (fun _ mem _ => mem) rfl rfl rfl rfl rfl
  · refine Calm.trans (s := s) (t := s.openArrivals call oracle marks found.arrivals)
      (Calm.of (fun b mem waits => ?_) rfl rfl rfl rfl rfl) (Calm.addEach _ _ _)
    rcases List.mem_append.mp mem with old | new
    · exact old
    · simp only [List.mem_singleton] at new
      rw [new] at waits
      cases waits

theorem Calm.closeArrivals (s : FlowDriverState) (id : Nat) : Calm s (s.closeArrivals id) :=
  Calm.quiet (closeArrivals_quiet s id) (closeArrivals_startedKeys s id)

/-- A read of an `Arrivals` that gives an item or ends it changes, of the other `Arrivals`, nothing a
read of them decides by. -/
theorem Calm.taken (s : FlowDriverState) (a : Arrivals) (change : Arrivals → Arrivals)
    (calmed : ∀ b, (change b).waiting = false) (records : List ArrivalRow) :
    Calm s { s with
      arrivalsMade := s.arrivalsMade.map fun b => if b.id == a.id then change b else b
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
  exact ⟨b₀, held₀, waits, rfl, Unmoved.same b₀ rfl rfl rfl rfl rfl⟩

theorem Calm.takeItem (s : FlowDriverState) (a : Arrivals) (env : ArrivalsEnv) (item : ArrivalItem) (follows : Bool) :
    Calm s (s.takeItem env a item follows) :=
  Calm.taken s a (fun b => { b with taken := b.taken ++ [item], follows := follows, waiting := false }) (fun _ => rfl) _

theorem Calm.endArrivals (s : FlowDriverState) (a : Arrivals) (follows : Bool) : Calm s (s.endArrivals a follows) :=
  Calm.taken s a (fun b => { b with state := .ended, follows := follows, waiting := false }) (fun _ => rfl) s.arrivalRows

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
    refine ⟨b₀, held, waits, rfl, ⟨fun _ _ => ⟨rfl, rfl, rfl, rfl⟩, ⟨s.freshOutcomes known, rfl, fun item mem => ?_⟩,
      fun key _ => itemsOf_of_none rfl (freshOutcomes_none s known) key⟩⟩
    obtain ⟨inMap, _⟩ := List.mem_filter.mp mem
    obtain ⟨o, oMem, rfl⟩ := List.mem_map.mp inMap
    cases has : b₀.sources.contains (.outcome o.1 o.2)
    · exact has
    · exact absurd (by simp only [waits, Bool.true_and, List.any_eq_true]; exact ⟨o, oMem, has⟩) woken

/-- A question the poll finds is kept, and wakes no `Arrivals`. -/
theorem Calm.asked (s : FlowDriverState) (key : Key) : Calm s (s.asked key).1 :=
  (Calm.keep s key .question).trans (AsksOnly.calm (asked_only s key))

/-- A give of deadlines wakes each `Arrivals` that waits with one of them as a source, and leaves every
other one as it was. -/
theorem Calm.due (s : FlowDriverState) (ds : List Deadline) (reading : Option Time) : Calm s (s.due ds reading) := by
  intro b mem waits
  obtain ⟨b₀, held, rfl⟩ := List.mem_map.mp mem
  by_cases woken : (b₀.waiting && ds.any fun d => b₀.sources.contains d.source) = true
  · rw [ite_eq_left woken] at waits; cases waits
  · rw [ite_eq_right woken] at waits ⊢
    refine ⟨b₀, held, waits, rfl, ⟨fun _ _ => ⟨rfl, rfl, rfl, rfl⟩, ⟨ds.map (·.item), rfl, fun item mem => ?_⟩,
      fun key _ => itemsOf_of_none rfl (deadlines_none ds) key⟩⟩
    obtain ⟨d, dMem, rfl⟩ := List.mem_map.mp mem
    cases has : b₀.sources.contains d.source
    · simpa [FlowDriverState.itemOf, Deadline.item, deadlineItem, Deadline.source] using has
    · exact absurd (by simp only [waits, Bool.true_and, List.any_eq_true]; exact ⟨d, dMem, has⟩) woken

/-- A deadline flow code makes wakes no `Arrivals` and leaves each as it was. -/
theorem Calm.deadline (s : FlowDriverState) (call : FlowCallPath) (time : Time) (fresh : Bool) :
    Calm s (s.deadline call time fresh).1 :=
  Calm.quiet (deadline_quiet s call time fresh) (by rw [(deadline_only s call time fresh).1])

/-- Nor does a notice flow code sends. -/
theorem Calm.notify (s : FlowDriverState) (call : FlowCallPath) (key : Key) : Calm s (s.notify call key).1 :=
  Calm.quiet (notify_quiet s call key) (by rw [(notify_only s call key).1])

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
  · rw [eq]; exact h.calm (Calm.takeItem s a env item true)
  · have held := (arrivalsOf_mem found).1
    rw [eq]
    rcases liveNext_cases s env a follows with ⟨item, _, eq'⟩ | ⟨_, _, eq'⟩ | ⟨none, notOver, eq'⟩ <;> rw [eq']
    · exact h.calm (Calm.takeItem s a env item false)
    · exact h.calm (Calm.endArrivals s a follows)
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

/-- In every record the driver reaches, each `Arrivals` that waits has what one that waits has
(`waitsFor`): the driver wakes it (`wake`) at each give of an item of a task it has as a source and
at the run's word that such a task started, and a source added to it wakes it, so nothing that would
let its read go on changes while it waits. -/
theorem Reachable.waits_decided {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    WaitsDecided s := by
  induction h with
  | start => exact nofun
  | createTop _ ih => exact ih.calm (Calm.quiet (create_quiet _ _) (create_startedKeys _ _))
  | create up _ _ ih => exact ih.calm (Calm.quiet (create_quiet _ _) (create_startedKeys _ _))
  | add call key cancelUnawaited _ ih => exact ih.calm (Calm.quiet (add_quiet _ _ _ _) (add_startedKeys _ _ _ _))
  | wait call key _ ih => exact ih.calm (Calm.quiet (wait_quiet _ _ _) (wait_startedKeys _ _ _))
  | followUp result _ ih => exact ih.calm (Calm.quiet (followUp_quiet replay _ result) (followUp_startedKeys replay _ result))
  | give _ ih => exact ih.calm (Calm.give _)
  | cancelled call _ ih => exact ih.calm (Calm.cancelled _ call)
  | ended call how _ ih => exact ih.calm (Calm.ended _ call how)
  | attach _ ih => exact ih.calm (Calm.quiet (attach_quiet _) rfl)
  | closeStuck ready _ ih => exact ih.calm (Calm.closeStuck _ ready)
  | endStuck ready _ ih => exact ih.calm (Calm.endStuck _ ready)
  | cancelRest _ ih => exact ih.calm (Calm.cancelRest _)
  | closeRest _ ih => exact ih.calm (Calm.closeEach _ _)
  | emitted key _ ih => exact ih.calm (Calm.keep _ key .row)
  | read call key _ ih => exact ih.calm (Calm.read _ call key)
  | nextItem call id _ ih => exact ih.calm (Calm.nextItem _ call id)
  | arrivals call oracle marks sources _ ih => exact ih.calm (Calm.arrivals _ call oracle marks sources)
  | addSource id source _ ih => exact ih.calm (Calm.addSource _ id source)
  | nextArrival env call id reached ih => exact ih.nextArrival reached.arrivalsHold.agree env call id
  | closeArrivals id _ ih => exact ih.calm (Calm.closeArrivals _ id)
  | started key _ ih => exact ih.calm (Calm.started _ key)
  | asked key _ ih => exact ih.calm (Calm.asked _ key)
  | answer key number _ ih => exact ih.calm (AsksOnly.calm (answer_only _ key number))
  | notify call key _ ih => exact ih.calm (Calm.notify _ call key)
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
