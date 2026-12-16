import Contraagent.Dispatch.Flow.Started
import Contraagent.Dispatch.Flow.Places

/-!
# What flow code gets of an `Arrivals`

The calls flow code makes on an `Arrivals`, as `contraagent.arrivals` tells flow code of them. A read
in a flow call other than the one that created the `Arrivals` is refused (`nextArrival_refused`), and
so is closing an `EmittedRows` while an open `Arrivals` reads it (`closeRows_refused`); the
`EmittedRows` of an `Arrivals` that is not open are not open (`Reachable.rowsShut`), so closing one
of them changes nothing (`Reachable.closeRows_after`); a source an `Arrivals`
cannot take is refused and nothing changes (`addSource_refused`), and one it can take joins it and
wakes it (`addSource_joins`). Its iteration ends exactly once every source of it ended
(`Reachable.nextArrival_ended_iff`). Once it gave as many items as its record holds, it is past the
record's end, and gives its next item in the order its items arrive (`nextArrival_past`); so does one
given no record. At a place where the record names an item that cannot come from the record, it
chooses anew in that order (`nextArrival_anew`). The run's word that a task started wakes each
`Arrivals` that waits with a source of the task (`started_unwaits`), and one that follows its record
there, at a result or a row of that task that the run did not carry, chooses anew (`started_leaves`, restated for the outcome of
a notice to the task, which the start does not decide).
-/

namespace Contraagent

namespace FlowDriverState

/-- A read of an `Arrivals` in a flow call other than the one that created it is refused, and nothing
changes. -/
theorem nextArrival_refused (s : FlowDriverState) (env : ArrivalsEnv) {id : Nat} {a : Arrivals}
    (found : s.arrivalsOf id = some a) {call : FlowCallPath} (other : a.call ≠ call) :
    s.nextArrival env call id = (s, .refused) := by
  unfold FlowDriverState.nextArrival
  rw [found]
  dsimp only
  rw [ite_eq_left (bne_iff_ne.mpr other)]

/-- Closing an `EmittedRows` that an open `Arrivals` reads is refused, and nothing changes. -/
theorem closeRows_refused (s : FlowDriverState) {id : Nat} (read : s.readByOpen id = true) : s.closeRows id = s := by
  rcases closeRows_cases s id with eq | ⟨_, _, _, unread, _⟩ | ⟨_, _, _, unread, _, _, _⟩
  · exact eq
  · rw [read] at unread; cases unread
  · rw [read] at unread; cases unread

/-- A source that an `Arrivals` cannot take, for the `Arrivals` is not open or the source may not join
it (`fits`), is refused, and nothing changes. -/
theorem addSource_refused (s : FlowDriverState) {id : Nat} {a : Arrivals} (found : s.arrivalsOf id = some a)
    (source : ArrivalSource) (refused : a.state ≠ .«open» ∨ s.fits a source = false) : s.addSource id source = s := by
  rcases addSource_cases s id source with eq | ⟨a', _, found', _, opened, fits, _⟩
  · exact eq
  · rw [found] at found'
    cases found'
    rcases refused with closed | unfit
    · exact absurd opened closed
    · rw [fits] at unfit; cases unfit

theorem enqueue_made (s : FlowDriverState) (key : Key) : (s.enqueue key).arrivalsMade = s.arrivalsMade := by
  rcases enqueue_cases s key with ⟨eq, _⟩ | ⟨_, _, _, eq⟩ | ⟨_, _, _, eq⟩ <;> rw [eq]

theorem ownWaited_made (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) :
    (s.ownWaited call key).arrivalsMade = s.arrivalsMade := by
  unfold FlowDriverState.ownWaited
  cases call with
  | none => rfl
  | some path => dsimp only; split <;> rfl

/-- A source that an open `Arrivals` can take joins it, after its sources, and the `Arrivals` no longer
waits: its flow code asks it again, and its items come from then on in the order they arrive. -/
theorem addSource_joins (s : FlowDriverState) {id : Nat} {a : Arrivals} (found : s.arrivalsOf id = some a)
    (source : ArrivalSource) {key : Key} (keyed : s.sourceKey source = some key) (opened : a.state = .«open»)
    (fits : s.fits a source = true) :
    (s.addSource id source).arrivalsOf id = some { a with sources := a.sources ++ [source], waiting := false } := by
  unfold FlowDriverState.addSource
  rw [found, keyed]
  dsimp only
  rw [ite_eq_left (by simp [opened, fits])]
  have isId := (arrivalsOf_mem found).2
  have changed := arrivalsOf_map (s := s)
    (t := s.setArrivals id fun b => { b with sources := b.sources ++ [source], waiting := false })
    _ (fun b => by by_cases its : (b.id == id) = true <;> simp [its]) rfl id
  unfold FlowDriverState.arrivalsOf at changed found ⊢
  split
  · rw [enqueue_made, ownWaited_made, changed, found]
    simp [isId]
  · rw [changed, found]
    simp [isId]

/-- An `Arrivals` that follows its record and gave as many items as the record holds is past the
record's end: a read of it gives its next item in the order its items arrive (`liveNext`), and it
still follows its record until it gives an item of its own, which the driver records. An `Arrivals`
given no record is past its end at once. -/
theorem nextArrival_past (s : FlowDriverState) (env : ArrivalsEnv) {id : Nat} {a : Arrivals}
    (found : s.arrivalsOf id = some a) (opened : a.state = .«open») (follows : a.follows = true)
    (past : a.oracle.length ≤ a.taken.length) : s.nextArrival env a.call id = s.liveNext env a true := by
  unfold FlowDriverState.nextArrival
  rw [found]
  simp [opened, follows, List.getElem?_eq_none past]

/-- An `Arrivals` that follows its record, where the record names an item at its place that cannot
come from the record, chooses anew: it gives its next item in the order its items arrive, no longer
following its record, and the driver records each item it gives from that place. The item cannot come
from the record when flow code did not add its source by then (`offers`); or when it is not available
from the record (`fromRecord`: its task started in the current invocation, it is a row past those
the skipped result counts, or the run marks another attempt than the record does) and is lost to it
(`lost`: its task started, or its result was given). -/
theorem nextArrival_anew (s : FlowDriverState) (env : ArrivalsEnv) {id : Nat} {a : Arrivals}
    (found : s.arrivalsOf id = some a) (opened : a.state = .«open») (follows : a.follows = true) {item : ArrivalItem}
    (at_ : a.oracle[a.taken.length]? = some item)
    (cannot : s.offers a item = false ∨ (s.fromRecord env item a.markAt = false ∧ s.lost env item a.markAt = true)) :
    s.nextArrival env a.call id = s.liveNext env a false := by
  unfold FlowDriverState.nextArrival
  rw [found]
  simp only [bne_self_eq_false, opened, Bool.false_eq_true, ↓reduceIte, follows, Bool.not_true, at_]
  rcases cannot with unoffered | ⟨unrecorded, lost⟩
  · rw [ite_eq_right (by simp [unoffered]), ite_eq_left (by simp [unoffered])]
  · rw [ite_eq_right (by simp [unrecorded]), ite_eq_left (by simp [lost])]

/-- The run's word that a task started wakes each `Arrivals` with a source of the task: none of them
waits. -/
theorem started_unwaits (s : FlowDriverState) (key : Key) :
    ∀ b ∈ (s.started key).arrivalsMade, s.sourceOf b key = true → b.waiting = false := by
  intro b mem source
  obtain ⟨b₀, _, is⟩ := List.mem_map.mp mem
  by_cases its : (b₀.waiting && s.sourceOf b₀ key) = true
  · rw [ite_eq_left its] at is
    rw [← is]
  · rw [ite_eq_right its] at is
    subst is
    simpa [source] using its

/-- Once the run told the driver that a task started, an `Arrivals` that follows its record, at a
result, a row or a question of that task whose result is not a skipped one, chooses anew: what the
task gives from now on is new. A row the run carried is not lost so: it is a copy of a row of the
life it came from, and may be the one the record names. An outcome of a notice to the task is not lost so: the notice may be
one the record names; nor is a deadline, which is of no task. -/
theorem started_leaves (s : FlowDriverState) (key : Key) (env : ArrivalsEnv) {id : Nat} {a : Arrivals}
    (found : (s.started key).arrivalsOf id = some a) (opened : a.state = .«open») (follows : a.follows = true)
    {item : ArrivalItem} (at_ : a.oracle[a.taken.length]? = some item) (its : item.key = key)
    (notice : item.notice = none) (deadline : item.deadline = none) (unskipped : (s.started key).skippedOf key = false)
    (uncarried : env.carriedRow item = false) :
    (s.started key).nextArrival env a.call id = (s.started key).liveNext env a false := by
  refine nextArrival_anew _ env found opened follows at_ (Or.inr ⟨?_, ?_⟩)
  · unfold FlowDriverState.fromRecord
    rw [its, unskipped, notice, deadline, uncarried]
    simp
  · unfold FlowDriverState.lost
    have started : (s.started key).startedKeys.contains key = true := by
      show (if s.startedKeys.contains key then s.startedKeys else s.startedKeys ++ [key]).contains key = true
      split
      · assumption
      · simp
    rw [notice, deadline, uncarried]
    simp only [Option.isSome_none, Bool.or_self, Bool.false_eq_true, ↓reduceIte]
    rw [its, started, Bool.true_or]

/-- In every record the driver reaches, a read of an open `Arrivals` in its flow call ends the
iteration exactly once every source of it ended: each `EmittedRows` it reads ended, or got every row
given once its task's result was given, and the result of each task it has as a source was given. -/
theorem Reachable.nextArrival_ended_iff {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s)
    (env : ArrivalsEnv) {id : Nat} {a : Arrivals} (found : s.arrivalsOf id = some a) (opened : a.state = .«open») :
    (s.nextArrival env a.call id).2 = .ended ↔ a.sources.all (s.sourceOver a) = true := by
  have gave := h.arrivalsHold.gave
  have held := (arrivalsOf_mem found).1
  have agree := h.arrivalsHold.agree
  constructor
  · intro ended
    have liveOver : ∀ follows, (s.liveNext env a follows).2 = .ended → a.sources.all (s.sourceOver a) = true := by
      intro follows ended'
      rcases liveNext_cases s env a follows with ⟨_, _, is'⟩ | ⟨_, over, _⟩ | ⟨_, _, is'⟩
      · rw [is'] at ended'; cases ended'
      · exact over
      · rw [is'] at ended'; cases ended'
    unfold FlowDriverState.nextArrival at ended
    rw [found] at ended
    simp only [bne_self_eq_false, Bool.false_eq_true, ↓reduceIte, opened] at ended
    split at ended
    · exact liveOver false ended
    · split at ended
      · exact liveOver true ended
      · split at ended
        · cases ended
        · split at ended
          · exact liveOver false ended
          · cases ended
  · intro over
    /- No item given is the next of one of its sources. -/
    have unoffered : ∀ x ∈ s.gave, s.offers a x = false := by
      intro x mem
      cases offers : s.offers a x
      · rfl
      · have givenX := (gave x).mp mem
        rcases offers_cases offers with ⟨row, source, untaken, formed⟩ | ⟨n, r, row, rMem, reads, key, rOpen, taken, notice⟩
        · have taken := List.all_eq_true.mp over _ source
          exact absurd (sourceOver_taken s a mem row formed taken) untaken
        · have source : ArrivalSource.rows r.id ∈ a.sources := by simpa [Arrivals.reads, List.contains_iff_mem] using reads
          have ended := List.all_eq_true.mp over _ source
          simp only [FlowDriverState.sourceOver, List.all_eq_true] at ended
          have rEnded := ended r rMem
          simp only [bne_self_eq_false, Bool.false_or] at rEnded
          rw [next_ended_iff, rOpen] at rEnded
          simp only [bne_self_eq_false, Bool.false_or, Bool.and_eq_true, Bool.not_eq_true', decide_eq_false_iff_not,
            Nat.not_lt] at rEnded
          rw [givenItem_counted s notice, row] at givenX
          simp only [decide_eq_true_eq] at givenX
          rw [← key, ← taken] at givenX
          omega
    have none : s.gave.find? (s.offers a) = none := List.find?_eq_none.mpr fun x mem => by simp [unoffered x mem]
    have liveEnds : ∀ follows, (s.liveNext env a follows).2 = .ended := by
      intro follows
      rcases liveNext_cases s env a follows with ⟨_, some, _⟩ | ⟨_, _, is⟩ | ⟨_, notOver, _⟩
      · rw [none] at some; cases some
      · rw [is]
      · rw [over] at notOver; cases notOver
    unfold FlowDriverState.nextArrival
    rw [found]
    simp only [bne_self_eq_false, Bool.false_eq_true, ↓reduceIte, opened]
    split
    · exact liveEnds false
    · split
      · exact liveEnds true
      · rename_i item at_
        have unavailable : (s.offers a item && s.fromRecord env item a.markAt) = false := by
          cases offers : s.offers a item
          · rfl
          · cases recorded : s.fromRecord env item a.markAt
            · rfl
            · unfold FlowDriverState.fromRecord at recorded
              simp only [Bool.and_eq_true] at recorded
              have given := (gave item).mpr recorded.1.1
              rw [unoffered item given] at offers
              cases offers
        rw [ite_eq_right (by simp [unavailable])]
        have leaves : (!s.offers a item || s.lost env item a.markAt) = true := by
          cases offers : s.offers a item
          · rfl
          · rcases offers_cases offers with ⟨row, source, untaken, formed⟩ | ⟨n, r, row, rMem, reads, key, rOpen, taken, notice⟩
            · have taken := List.all_eq_true.mp over _ source
              cases ask : item.ask with
              | none => exact absurd (sourceOver_taken' s a row formed ask taken) untaken
              | some n =>
                obtain ⟨done, notice, deadline⟩ := sourceOver_ask s a formed ask taken
                have unrecorded : s.fromRecord env item a.markAt = false := by
                  simpa [offers] using unavailable
                simp [FlowDriverState.lost, notice, deadline, done, unrecorded]
            · have source : ArrivalSource.rows r.id ∈ a.sources := by
                simpa [Arrivals.reads, List.contains_iff_mem] using reads
              have ended := List.all_eq_true.mp over _ source
              simp only [FlowDriverState.sourceOver, List.all_eq_true] at ended
              have rEnded := ended r rMem
              simp only [bne_self_eq_false, Bool.false_or] at rEnded
              rw [next_ended_iff, rOpen] at rEnded
              simp only [bne_self_eq_false, Bool.false_or, Bool.and_eq_true] at rEnded
              have recorded : s.fromRecord env item a.markAt = false := by
                simp only [offers, Bool.true_and] at unavailable
                exact unavailable
              unfold FlowDriverState.lost
              obtain ⟨n₀, _, d₀⟩ := counted_fields notice
              rw [n₀, d₀]
              simp only [Option.isSome_none, Bool.or_self, Bool.false_eq_true, ↓reduceIte]
              rw [recorded, ← key, rEnded.2]
              simp
        rw [ite_eq_left leaves]
        exact liveEnds false

/-- A row a read of an `Arrivals` records is of the item it gives, at its place, with the mark the
run answers for that item. -/
theorem nextArrival_new_row (s : FlowDriverState) (env : ArrivalsEnv) (call : FlowCallPath) (id : Nat)
    {row : ArrivalRow} (grown : (s.nextArrival env call id).1.arrivalRows = row :: s.arrivalRows) :
    row.mark = env.markOf row.item := by
  have none : ∀ (t : FlowDriverState), t.arrivalRows = s.arrivalRows → t.arrivalRows = row :: s.arrivalRows → False :=
    fun t same grown' => List.cons_ne_self row s.arrivalRows (grown'.symm.trans same)
  rcases nextArrival_cases s env call id with ⟨eq, _⟩ | ⟨a, _, _, _, ⟨item, _, _, _, _, eq⟩ | ⟨follows, _, _, eq⟩
      | ⟨_, _, _, _, _, _, eq⟩⟩
  · rw [eq] at grown; exact (none s rfl grown).elim
  · rw [eq] at grown; exact (none _ rfl grown).elim
  · rw [eq] at grown
    rcases liveNext_cases s env a follows with ⟨item, _, eq'⟩ | ⟨_, _, eq'⟩ | ⟨_, _, eq'⟩ <;> rw [eq'] at grown
    · have same := (List.cons.inj grown).1
      rw [← same]
    · exact (none _ rfl grown).elim
    · exact (none _ rfl grown).elim
  · rw [eq] at grown; exact (none _ rfl grown).elim

/-! ## The `EmittedRows` of an `Arrivals` that is not open are not open -/

/-- Each open `EmittedRows` that an `Arrivals` reads is read by an open one: an `Arrivals` that ends
or is closed ends or closes each `EmittedRows` it reads. -/
def RowsShut (s : FlowDriverState) : Prop :=
  ∀ a ∈ s.arrivalsMade, ∀ r ∈ s.emittedRows, a.reads r = true → r.state = .«open» → a.state = .«open»

theorem RowsShut.same {s t : FlowDriverState} (h : RowsShut s) (made : t.arrivalsMade = s.arrivalsMade)
    (rows : t.emittedRows = s.emittedRows) : RowsShut t := by
  intro a mem r rMem; rw [made] at mem; rw [rows] at rMem; exact h a mem r rMem

/-- A call that changes each `Arrivals` in neither its sources nor whether it is open, but for ones
it ends or closes with each `EmittedRows` they read, and opens no `EmittedRows`, keeps them shut. -/
theorem RowsShut.map {s t : FlowDriverState} (h : RowsShut s) (g : Arrivals → Arrivals) (f : EmittedRows → EmittedRows)
    (madeIs : t.arrivalsMade = s.arrivalsMade.map g) (rowsIs : t.emittedRows = s.emittedRows.map f)
    (ids : ∀ r, (f r).id = r.id) (reopen : ∀ r, (f r).state = .«open» → r.state = .«open»)
    (gs : ∀ a ∈ s.arrivalsMade, (g a).sources = a.sources
      ∧ ((g a).state = a.state ∨ ∀ r ∈ s.emittedRows, a.reads r = true → (f r).state ≠ .«open»)) :
    RowsShut t := by
  intro b mem r' rMem reads opened
  rw [madeIs] at mem
  rw [rowsIs] at rMem
  obtain ⟨a, held, rfl⟩ := List.mem_map.mp mem
  obtain ⟨r, rHeld, rfl⟩ := List.mem_map.mp rMem
  have readsA : a.reads r = true := by
    simpa [Arrivals.reads, (gs a held).1, ids] using reads
  rcases (gs a held).2 with same | closes
  · rw [same]; exact h a held r rHeld readsA (reopen r opened)
  · exact absurd opened (closes r rHeld readsA)

theorem create_made (s : FlowDriverState) (parent : Option FlowCallPath) :
    (s.create parent).1.arrivalsMade = s.arrivalsMade := by
  cases parent <;> rfl

theorem add_made (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) (cancellable : Bool) :
    (s.add call key cancellable).arrivalsMade = s.arrivalsMade := by
  unfold FlowDriverState.add
  rw [enqueue_made]
  unfold FlowDriverState.created
  cases call with
  | none => rfl
  | some path => dsimp only; split <;> rfl

theorem wait_made (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) :
    (s.wait call key).1.arrivalsMade = s.arrivalsMade := by
  unfold FlowDriverState.wait
  split
  · exact ownWaited_made s call key
  · dsimp only
    rw [enqueue_made]
    unfold FlowDriverState.waiting
    cases call <;> exact ownWaited_made s _ key

theorem waited_made (s : FlowDriverState) (call : Option FlowCallPath) (stop : Stop) (past : Bool) :
    (s.waited call stop past).1.arrivalsMade = s.arrivalsMade := by
  unfold FlowDriverState.waited
  cases call with
  | none => rfl
  | some path => dsimp only; split <;> rfl

theorem cancelTask_made (s : FlowDriverState) (key : Key) :
    (s.cancelTask key).arrivalsMade = s.arrivalsMade ∧ (s.cancelTask key).emittedRows = s.emittedRows := by
  rcases cancelTask_cases s key with ⟨_, eq⟩ | ⟨_, eq⟩ <;> rw [eq] <;> exact ⟨rfl, rfl⟩

theorem next_reopen (r : EmittedRows) (count : Nat) (over : Bool) :
    (r.next count over).1.state = .«open» → r.state = .«open» := by
  unfold EmittedRows.next
  split
  · exact id
  · split
    · exact fun _ => by simpa using (by assumption : ¬(r.state != .«open») = true)
    · split
      · intro ended; cases ended
      · exact fun _ => by simpa using (by assumption : ¬(r.state != .«open») = true)

theorem RowsShut.wake {s : FlowDriverState} (h : RowsShut s) (key : Key) (rows : List EmittedRows)
    (f : EmittedRows → EmittedRows) (rowsIs : rows = s.emittedRows.map f) (ids : ∀ r, (f r).id = r.id)
    (reopen : ∀ r, (f r).state = .«open» → r.state = .«open») :
    RowsShut { s with arrivalsMade := s.wake key, emittedRows := rows } :=
  h.map (fun a => if a.waiting && s.sourceOf a key then { a with waiting := false } else a) f rfl rowsIs ids reopen
    fun a _ => by by_cases its : (a.waiting && s.sourceOf a key) = true <;> simp [its]

theorem RowsShut.give {s : FlowDriverState} (h : RowsShut s) : RowsShut s.give.1 := by
  have giveRow : ∀ (t : FlowDriverState) (key : Key), RowsShut t → RowsShut (t.giveRow key) := fun t key ht =>
    ht.wake key _ (fun rows => if rows.key == key && rows.state == .«open» && rows.waiting && rows.taken == t.rowsGiven key then
        { rows with taken := rows.taken + 1, numbers := rows.numbers ++ [rows.taken], waiting := false } else rows) rfl
      (fun r => by split <;> rfl) (fun r => by split <;> simp_all)
  have got : ∀ (t : FlowDriverState) (result : FlowResult), RowsShut t → RowsShut (t.got result) := by
    intro t result ht
    unfold FlowDriverState.got
    split
    · exact ht.same rfl rfl
    · exact ht.wake result.key _ (fun rows => if rows.key == result.key && rows.state == .«open» && rows.waiting then
          { rows with state := .ended, waiting := false } else rows) rfl (fun r => by split <;> rfl)
        (fun r => by split <;> simp_all)
  rcases give_cases s with ⟨key, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨result, _, _, _, _, eq⟩ | ⟨result, _, _, _, eq⟩
    <;> rw [eq]
  · exact giveRow _ key (h.same rfl rfl)
  · exact h
  · exact giveRow _ _ h
  · refine got _ result (h.same ?_ ?_) <;> (unfold FlowDriverState.takeNext; split <;> rfl)

theorem RowsShut.unwait {s : FlowDriverState} (h : RowsShut s) (affected : FlowCallPath → Bool) (t : FlowDriverState)
    (made : t.arrivalsMade = unwaitArrivals s.arrivalsMade affected) (rows : t.emittedRows = unwaitRows s.emittedRows affected) :
    RowsShut t :=
  h.map _ _ made rows (fun r => by split <;> rfl) (fun r => by split <;> simp_all)
    fun a _ => by by_cases its : affected a.call = true <;> simp [its]

theorem RowsShut.endCall {s : FlowDriverState} (h : RowsShut s) (agree : ArrivalsAgree s) (call : FlowCallPath)
    (state : FlowCallState) : RowsShut (s.endCall call state) := by
  rcases endCall_made s call state with ⟨made, rows⟩ | ⟨made, rows⟩
  · exact h.same made rows
  · refine h.map _ (fun r => if r.call == call && r.state == .«open» then { r with state := .closed, waiting := false } else r)
      made rows (fun r => by split <;> rfl) (fun r => by split <;> simp_all) fun a held => ?_
    refine ⟨by split <;> rfl, ?_⟩
    by_cases its : (a.call == call && a.state == .«open») = true
    · refine Or.inr fun r rMem reads => ?_
      have rCall := ((agree.each a held).read r rMem reads).1
      simp only [Bool.and_eq_true, beq_iff_eq] at its
      by_cases opened : r.state = .«open»
      · simp [rCall, its.1, opened]
      · simp [opened]
    · exact Or.inl (by simp [its])

theorem RowsShut.closeEach {s : FlowDriverState} (h : RowsShut s) (hold : ArrivalsHold s) (paths : List FlowCallPath) :
    RowsShut (paths.foldl (fun s path => s.endCall path .closed) s) := by
  induction paths generalizing s with
  | nil => exact h
  | cons path rest ih =>
    exact ih (h.endCall hold.agree path .closed) (hold.quiet (endCall_quiet s path .closed))

theorem RowsShut.setArrivals {s : FlowDriverState} (h : RowsShut s) (id : Nat) (change : Arrivals → Arrivals)
    (keeps : ∀ a ∈ s.arrivalsMade, a.id = id → (change a).sources = a.sources ∧ (change a).state = a.state) :
    RowsShut (s.setArrivals id change) :=
  h.map (fun b => if b.id == id then change b else b) (fun r => r) rfl (by rw [List.map_id']; rfl) (fun _ => rfl)
    (fun _ opened => opened)
    fun a held => by
      by_cases its : (a.id == id) = true
      · rw [ite_eq_left its]
        exact ⟨(keeps a held (beq_iff_eq.mp its)).1, Or.inl (keeps a held (beq_iff_eq.mp its)).2⟩
      · rw [ite_eq_right its]; exact ⟨rfl, Or.inl rfl⟩

theorem RowsShut.addSource {s : FlowDriverState} (h : RowsShut s) (agree : ArrivalsAgree s) (id : Nat)
    (source : ArrivalSource) : RowsShut (s.addSource id source) := by
  have joined : ∀ {a : Arrivals}, s.arrivalsOf id = some a → a.state = .«open» →
      RowsShut (s.setArrivals id fun b => { b with sources := b.sources ++ [source], waiting := false }) := by
    intro a found opened b mem r rMem reads _
    obtain ⟨b₀, held, is⟩ := List.mem_map.mp mem
    by_cases its : (b₀.id == id) = true
    · rw [ite_eq_left its] at is
      rw [← is]
      have same := agree.same_id held (arrivalsOf_mem found).1 ((beq_iff_eq.mp its).trans (arrivalsOf_mem found).2.symm)
      rw [same]
      exact opened
    · rw [ite_eq_right its] at is
      subst is
      exact h b₀ held r rMem reads ‹_›
  rcases addSource_cases s id source with eq | ⟨a, key, found, _, opened, _, ⟨_, eq⟩ | ⟨_, eq⟩⟩ <;> rw [eq]
  · exact h
  · exact ((joined found opened).same (ownWaited_made _ _ _) (ownWaited_rows _ _ _).1).same (enqueue_made _ _)
      (enqueue_rows _ _)
  · exact joined found opened

/-- The run's word that it knows outcomes changes no `Arrivals` but in whether it waits, and no
`EmittedRows`. -/
theorem RowsShut.raiseAsks {s : FlowDriverState} (h : RowsShut s) (key : Key) (count : Nat) :
    RowsShut (s.raiseAsks key count) := by
  by_cases fewer : count ≤ s.asksGivenOf key
  · exact h.same (by simp [FlowDriverState.raiseAsks, fewer]) rfl
  · exact (h.wake key s.emittedRows (fun r => r) (by rw [List.map_id']) (fun _ => rfl) (fun _ o => o)).same
      (by simp [FlowDriverState.raiseAsks, fewer]) rfl

theorem RowsShut.due {s : FlowDriverState} (h : RowsShut s) (ds : List Deadline) (reading : Option Time) :
    RowsShut (s.due ds reading) := by
  intro b mem r rMem reads opened
  obtain ⟨b₀, held, is⟩ := List.mem_map.mp mem
  by_cases its : (b₀.waiting && ds.any fun d => b₀.sources.contains d.source) = true
  · rw [ite_eq_left its] at is
    subst is
    exact h b₀ held r rMem reads opened
  · rw [ite_eq_right its] at is
    subst is
    exact h b₀ held r rMem reads opened

theorem RowsShut.decided {s : FlowDriverState} (h : RowsShut s) (handles : List Nat) (known : List (Key × Nat)) :
    RowsShut (s.decided handles known) := by
  intro b mem r rMem reads opened
  obtain ⟨b₀, held, is⟩ := List.mem_map.mp mem
  by_cases its : (b₀.waiting && known.any fun o => b₀.sources.contains (.outcome o.1 o.2)) = true
  · rw [ite_eq_left its] at is
    subst is
    exact h b₀ held r rMem reads opened
  · rw [ite_eq_right its] at is
    subst is
    exact h b₀ held r rMem reads opened

theorem RowsShut.addEach {s : FlowDriverState} (h : RowsShut s) (agree : ArrivalsAgree s) (bound : ∀ r ∈ s.emittedRows, r.id < s.emittedIds)
    (distinct : s.emittedRows.Pairwise fun a b => a.id ≠ b.id) (id : Nat) (sources : List ArrivalSource) :
    RowsShut (sources.foldl (fun t source => t.addSource id source) s) := by
  induction sources generalizing s with
  | nil => exact h
  | cons source rest ih =>
    exact ih (h.addSource agree id source) (agree.addSource distinct bound id source)
      (fun r mem => by rw [(addSource_rows s id source).1, (addSource_rows s id source).2] at *; exact bound r mem)
      (by rw [(addSource_rows s id source).1]; exact distinct)

theorem next_ended_state (r : EmittedRows) (count : Nat) (over : Bool) (ended : (r.next count over).2 = .ended) :
    (r.next count over).1.state ≠ .«open» := by
  unfold EmittedRows.next at ended ⊢
  split
  · simpa using (by assumption : (r.state != .«open») = true)
  · rename_i opened
    rw [ite_eq_right opened] at ended
    split
    · rename_i fresh
      rw [ite_eq_left fresh] at ended; cases ended
    · rename_i fresh
      rw [ite_eq_right fresh] at ended
      split
      · simp
      · rename_i over
        rw [ite_eq_right over] at ended; cases ended

theorem RowsShut.nextArrival {s : FlowDriverState} (h : RowsShut s) (agree : ArrivalsAgree s) (env : ArrivalsEnv)
    (call : FlowCallPath) (id : Nat) : RowsShut (s.nextArrival env call id).1 := by
  have takes : ∀ (a : Arrivals) (item : ArrivalItem) (follows : Bool), RowsShut (s.takeItem env a item follows) :=
    fun a item follows => h.map _ _ rfl rfl (fun r => by split; exact next_id _ _ _; rfl)
      (fun r => by split; exact next_reopen _ _ _; exact fun opened => opened)
      fun b _ => by by_cases its : (b.id == a.id) = true <;> simp [its]
  rcases nextArrival_cases s env call id with ⟨eq, _⟩ | ⟨a, found, _, _, ⟨item, _, _, _, _, eq⟩ | ⟨follows, _, _, eq⟩
      | ⟨_, _, _, _, _, _, eq⟩⟩
  · rw [eq]; exact h
  · rw [eq]; exact takes a item true
  · rw [eq]
    have held := (arrivalsOf_mem found).1
    rcases liveNext_cases s env a follows with ⟨item, _, eq'⟩ | ⟨_, over, eq'⟩ | ⟨_, _, eq'⟩ <;> rw [eq']
    · exact takes a item false
    · refine h.map _ _ rfl rfl (fun r => by split; exact next_id _ _ _; rfl)
        (fun r => by split; exact next_reopen _ _ _; exact fun opened => opened) fun b bHeld => ?_
      by_cases its : (b.id == a.id) = true
      · have same := agree.same_id bHeld held (beq_iff_eq.mp its)
        subst same
        refine ⟨by simp, Or.inr fun r rMem reads => ?_⟩
        rw [ite_eq_left reads]
        have source : ArrivalSource.rows r.id ∈ b.sources := by simpa [Arrivals.reads, List.contains_iff_mem] using reads
        have ended := List.all_eq_true.mp over _ source
        simp only [FlowDriverState.sourceOver, List.all_eq_true] at ended
        have rEnded := ended r rMem
        simp only [bne_self_eq_false, Bool.false_or, beq_iff_eq] at rEnded
        exact next_ended_state _ _ _ rEnded
      · simp [its]
    · exact h.setArrivals a.id _ fun _ _ _ => ⟨rfl, rfl⟩
  · rw [eq]; exact h.setArrivals id _ fun _ _ _ => ⟨rfl, rfl⟩

theorem RowsShut.closeArrivals {s : FlowDriverState} (h : RowsShut s) (agree : ArrivalsAgree s) (id : Nat) :
    RowsShut (s.closeArrivals id) := by
  rcases closeArrivals_cases s id with eq | ⟨a, found, _, eq⟩ <;> rw [eq]
  · exact h
  · have held := (arrivalsOf_mem found).1
    have closed : RowsShut (s.closedArrivals a) := by
      refine h.map _ (fun rows => if a.reads rows && rows.state == .«open» then { rows with state := .closed, waiting := false }
          else rows) rfl rfl (fun r => by split <;> rfl) (fun r => by split <;> simp_all) fun b bHeld => ?_
      by_cases its : (b.id == a.id) = true
      · have same := agree.same_id bHeld held (beq_iff_eq.mp its)
        subst same
        refine ⟨by simp, Or.inr fun r _ reads => ?_⟩
        by_cases opened : r.state = .«open»
        · simp [reads, opened]
        · simp [reads, opened]
      · simp [its]
    have each : ∀ (keys : List Key) (t : FlowDriverState), RowsShut t → RowsShut (keys.foldl FlowDriverState.letGo t) := by
      intro keys
      induction keys with
      | nil => exact fun _ ht => ht
      | cons key rest ih =>
        intro t ht
        refine ih _ ?_
        rcases letGo_cases t key with eq' | ⟨_, _, eq'⟩ <;> rw [eq']
        · exact ht
        · exact ht.same (cancelTask_made t key).1 (cancelTask_made t key).2
    exact each _ _ closed

theorem RowsShut.iterate {s : FlowDriverState} (h : RowsShut s) (agree : ArrivalsAgree s) (call : FlowCallPath)
    (key : Key) : RowsShut (s.iterate call key).1 := by
  have rowsIs : (s.iterate call key).1.emittedRows = s.emittedRows ++ [{ id := s.emittedIds, key := key, call := call }] := by
    unfold FlowDriverState.iterate
    dsimp only
    rw [enqueue_rows, (ownWaited_rows _ _ _).1, (ownWaited_rows _ _ _).2]
  have madeIs : (s.iterate call key).1.arrivalsMade = s.arrivalsMade := by
    unfold FlowDriverState.iterate
    dsimp only
    rw [enqueue_made]
    exact ownWaited_made _ _ _
  intro a mem r rMem reads opened
  rw [madeIs] at mem
  rw [rowsIs] at rMem
  rcases List.mem_append.mp rMem with old | new
  · exact h a mem r old reads opened
  · simp only [List.mem_singleton] at new
    subst new
    have below := (agree.each a mem).rowIds s.emittedIds (by simpa [Arrivals.reads, List.contains_iff_mem] using reads)
    omega

theorem RowsShut.nextRow {s : FlowDriverState} (h : RowsShut s) (call : FlowCallPath) (id : Nat) :
    RowsShut (s.nextRow call id).1 := by
  rcases nextRow_cases s call id with eq | eq <;> rw [eq]
  · exact h
  · exact h.map (fun a => a) _ (by rw [List.map_id']) rfl (fun r => by split; exact next_id _ _ _; rfl)
      (fun r => by split; exact next_reopen _ _ _; exact fun opened => opened) fun _ _ => ⟨rfl, Or.inl rfl⟩

theorem RowsShut.closeRows {s : FlowDriverState} (h : RowsShut s) (id : Nat) : RowsShut (s.closeRows id) := by
  have closed : RowsShut (s.closedRows id) :=
    h.map (fun a => a) _ (by rw [List.map_id']; rfl) rfl (fun r => by split <;> rfl) (fun r => by split <;> simp_all)
      fun _ _ => ⟨rfl, Or.inl rfl⟩
  rcases closeRows_cases s id with eq | ⟨_, _, _, _, eq⟩ | ⟨rows, _, _, _, _, _, eq⟩ <;> rw [eq]
  · exact h
  · exact closed
  · exact closed.same (cancelTask_made _ _).1 (cancelTask_made _ _).2

theorem RowsShut.arrivals {s : FlowDriverState} (h : RowsShut s) (agree : ArrivalsAgree s)
    (bound : ∀ r ∈ s.emittedRows, r.id < s.emittedIds) (distinct : s.emittedRows.Pairwise fun a b => a.id ≠ b.id)
    (call : FlowCallPath) (oracle : List ArrivalItem) (marks : List (Option ArrivalMark)) (sources : List ArrivalSource) :
    RowsShut (s.arrivals call oracle marks sources).1 := by
  rcases arrivals_cases s call oracle marks sources with ⟨eq, _⟩ | ⟨found, is, eq⟩ <;> rw [eq]
  · exact h
  · refine RowsShut.addEach ?_ (agree.openArrivals is oracle marks) bound distinct _ _
    intro a mem r rMem reads opened
    rcases List.mem_append.mp mem with old | new
    · exact h a old r rMem reads opened
    · simp only [List.mem_singleton] at new
      rw [new]

/-- In every record the driver reaches, each open `EmittedRows` that an `Arrivals` reads is read by
an open one. -/
theorem Reachable.rowsShut {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) : RowsShut s := by
  induction h with
  | start => exact nofun
  | createTop _ ih => exact ih.same (create_made _ _) (create_rows _ _)
  | create _ _ _ ih => exact ih.same (create_made _ _) (create_rows _ _)
  | add _ _ _ _ ih => exact ih.same (add_made _ _ _ _) (add_rows _ _ _ _)
  | wait _ _ _ ih => exact ih.same (wait_made _ _ _) (wait_rows _ _ _)
  | waited _ _ _ _ ih => exact ih.same (waited_made _ _ _ _) (waited_rows _ _ _ _)
  | followUp _ _ ih =>
    unfold FlowDriverState.followUp
    split <;> exact (ih.same rfl rfl).raiseAsks _ _
  | give _ ih => exact ih.give
  | cancelled call _ ih => exact ih.unwait (· == call) _ rfl rfl
  | ended call how reached ih =>
    unfold FlowDriverState.ended
    split
    · exact ih
    · split
      · exact ih
      · exact ih.endCall reached.arrivalsHold.agree _ _
  | attach _ ih => exact ih.same rfl rfl
  | closeStuck ready _ ih =>
    unfold FlowDriverState.closeStuck
    split
    · exact ih
    · exact ih.unwait _ _ rfl rfl
  | @endStuck s ready reached ih =>
    unfold FlowDriverState.endStuck
    split
    · exact ih.same rfl rfl
    · exact (ih.same (t := { s with stuck := [] }) rfl rfl).closeEach
        (reached.arrivalsHold.quiet (Quiet.same rfl rfl rfl rfl (fun _ => rfl) rfl rfl rfl rfl (fun _ mem => mem)
          (fun _ mem => mem))) _
  | cancelRest _ ih => exact ih.unwait (fun _ => true) _ rfl rfl
  | closeRest reached ih => exact ih.closeEach reached.arrivalsHold _
  | emitted _ _ ih => exact ih.same (by unfold FlowDriverState.emitted; split <;> rfl) (emitted_rows _ _)
  | iterate call key reached ih => exact ih.iterate reached.arrivalsHold.agree call key
  | nextRow call id _ ih => exact ih.nextRow call id
  | closeRows id _ ih => exact ih.closeRows id
  | arrivals call oracle marks sources reached ih =>
    exact ih.arrivals reached.arrivalsHold.agree reached.ids_distinct.1 reached.ids_distinct.2 call oracle marks sources
  | addSource id source reached ih => exact ih.addSource reached.arrivalsHold.agree id source
  | nextArrival env call id reached ih => exact ih.nextArrival reached.arrivalsHold.agree env call id
  | closeArrivals id reached ih => exact ih.closeArrivals reached.arrivalsHold.agree id
  | started key _ ih => exact ih.wake key _ (fun r => r) (by rw [List.map_id']; rfl) (fun _ => rfl) (fun _ o => o)
  | asked key _ ih =>
    rw [asked_eq]
    split
    · exact ih.same rfl rfl
    · exact (ih.raiseAsks _ _).same rfl rfl
  | iterateAsks call key _ ih => exact ih.same rfl rfl
  | nextAsk call id _ ih => exact ih.same rfl rfl
  | closeAsks id _ ih => exact ih.same rfl rfl
  | answer key number _ ih => exact ih.same rfl rfl
  | awaitOutcome call handle key known _ ih => rw [awaitOutcome_only _ call handle key known]; exact ih.same rfl rfl
  | decided handles known _ ih => exact ih.decided handles known
  | deadline call time fresh _ ih =>
    exact ih.same (by rw [(deadline_only _ call time fresh).1]) (by rw [(deadline_only _ call time fresh).1])
  | tick now _ ih => exact ih.due _ _
  | dueRecorded _ ih => exact ih.due _ _

/-- In every record the driver reaches, an `EmittedRows` that an `Arrivals` that is not open reads is
not open, so closing it, which an open `Arrivals` reading it no longer refuses, changes nothing. -/
theorem Reachable.closeRows_after {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) {id : Nat}
    (read : s.inArrivals id = true) : s.closeRows id = s := by
  rcases closeRows_cases s id with eq | ⟨rows, found, opened, unread, _⟩ | ⟨rows, found, opened, unread, _, _, _⟩
  · exact eq
  all_goals
    obtain ⟨a, held, source⟩ := List.any_eq_true.mp read
    obtain ⟨rowsHeld, rowsId⟩ := find_rows found
    have reads : a.reads rows = true := by simpa [Arrivals.reads, rowsId] using source
    have aOpen := h.rowsShut a held rows rowsHeld reads opened
    have byOpen : s.readByOpen id = true := List.any_eq_true.mpr ⟨a, held, by
      rw [aOpen]; simp only [beq_self_eq_true, Bool.true_and]; exact source⟩
    rw [unread] at byOpen
    cases byOpen

end FlowDriverState

/-- info: 'Contraagent.FlowDriverState.Reachable.closeRows_after' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.closeRows_after

/-- info: 'Contraagent.FlowDriverState.Reachable.nextArrival_ended_iff' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.nextArrival_ended_iff

end Contraagent
