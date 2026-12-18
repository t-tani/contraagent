import Contraagent.Dispatch.Flow.Started
import Contraagent.Dispatch.Flow.Places

/-!
# What flow code gets of an `Arrivals`

The calls flow code makes on an `Arrivals`, as `contraagent.arrivals` tells flow code of them. A read
in a flow call other than the one that created the `Arrivals` is refused (`nextArrival_refused`); a
source an `Arrivals` cannot take is refused and nothing changes (`addSource_refused`), and one it can
take joins it and wakes it (`addSource_joins`). Its iteration ends exactly once every source of it ended
(`Reachable.nextArrival_ended_iff`). Once it gave as many items as its record holds, it is past the
record's end, and gives its next item in the order its items arrive (`nextArrival_past`); so does one
given no record. At a place where the record names an item that cannot come from the record, it
chooses anew in that order (`nextArrival_anew`). The run's word that a task started wakes each
`Arrivals` that waits with the task as a source (`started_unwaits`), and one that follows its record
there, at a result, a row or a question of that task that the run did not carry, chooses anew
(`started_leaves`); not at the outcome of a notice to the task, which the start does not decide.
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

/-- The run's word that a task started wakes each `Arrivals` with the task as a source: none of them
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
iteration exactly once every source of it ended: of each task it has as a source, it gave the result,
which it gives after every row and every question given (`Reachable.result_after_items`); and it gave
each outcome and each deadline it has as a source. -/
theorem Reachable.nextArrival_ended_iff {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s)
    (env : ArrivalsEnv) {id : Nat} {a : Arrivals} (found : s.arrivalsOf id = some a) (opened : a.state = .«open») :
    (s.nextArrival env a.call id).2 = .ended ↔ a.sources.all (s.sourceOver a) = true := by
  have gave := h.arrivalsHold.gave
  have readers := h.readersAgree
  have held := (arrivalsOf_mem found).1
  have ha := h.arrivalsHold.agree.each a held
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
    /- An item that is the next of one of its sources, whose sources all ended, was not given, and
    is a row or a question of a task whose result was given. -/
    have ungiven : ∀ x, s.offers a x = true →
        x ∉ s.gave ∧ x.notice = none ∧ x.deadline = none ∧ s.isDone x.key = true := fun x offers =>
      ha.over_ungiven gave readers offers (List.all_eq_true.mp over _ (offers_cases offers).2.1)
    have unoffered : ∀ x ∈ s.gave, s.offers a x = false := by
      intro x mem
      cases offers : s.offers a x
      · rfl
      · exact absurd mem (ungiven x offers).1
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
          · obtain ⟨fresh, notice, deadline, done⟩ := ungiven item offers
            have unrecorded : s.fromRecord env item a.markAt = false := by
              simpa [offers] using unavailable
            have notGiven : s.givenItem item = false := by
              cases given : s.givenItem item
              · rfl
              · exact absurd ((gave item).mpr given) fresh
            unfold FlowDriverState.lost
            simp only [notice, deadline, Option.isSome_none, Bool.or_self, Bool.false_eq_true, ↓reduceIte, unrecorded,
              notGiven, done, Bool.not_false, Bool.and_true, Bool.or_true]
            split <;> rfl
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

end FlowDriverState

/-- info: 'Contraagent.FlowDriverState.Reachable.nextArrival_ended_iff' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.nextArrival_ended_iff

end Contraagent
