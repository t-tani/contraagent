import Contraagent.Dispatch.Flow.Started

/-!
# The clock and the records give the deadlines

A deadline (`contraagent.deadline`) is a source of an `Arrivals` whose one item the driver gives
once its time passes. The clock is an input: the run reads it (`tick`), and each deadline whose
time passed at that reading and that was not given is given in that step (`tick_gives`), with the
reading (`dueGiven`), and each `Arrivals` that waits with it as a source no longer waits
(`tick_wakes`): its flow code asks it again. A deadline given is not given again (`tick_once`), and
an `Arrivals` gives an item once (`Reachable.taken_once`). The clock gives no deadline before its
time (`tick_passed`).

While an `Arrivals` follows its record, the record gives the deadline it names at its place without
reading the clock (`dueRecorded`): it gives only deadlines that an open `Arrivals` that follows its
record names there, with the deadline's mark, of a source of the `Arrivals` (`dueRecorded_named`),
and it gives each of them (`dueRecorded_gives`). Both give through `due`, the only call that gives a
deadline: it gives the items of the deadlines it is given, after the items given (`due_gave`).

An `Arrivals` that waits for a deadline that was not given keeps the driver from closing its flow
call as stuck (`Reachable.arrivals_wait_open`, `closeStuck_pending`): the clock step gives the
deadline once its time passes, and wakes it.
-/

namespace Contraagent

namespace FlowDriverState

/-- A give of deadlines gives their items, in their order, after the items given, and notes each
with the reading that gave it. -/
theorem due_gave (s : FlowDriverState) (ds : List Deadline) (reading : Option Time) :
    (s.due ds reading).gave = s.gave ++ ds.map (·.item)
      ∧ (s.due ds reading).dueGiven = s.dueGiven ++ ds.map (·, reading) :=
  ⟨rfl, rfl⟩

/-- A give of deadlines wakes each `Arrivals` that waits with one of them as a source, and changes
no other. -/
theorem due_wakes (s : FlowDriverState) (ds : List Deadline) (reading : Option Time) :
    ∀ b ∈ (s.due ds reading).arrivalsMade, b.waiting = true →
      b ∈ s.arrivalsMade ∧ ∀ d ∈ ds, d.source ∉ b.sources := by
  intro b mem waits
  obtain ⟨b₀, held, rfl⟩ := List.mem_map.mp mem
  by_cases woken : (b₀.waiting && ds.any fun d => b₀.sources.contains d.source) = true
  · rw [ite_eq_left woken] at waits; cases waits
  · rw [ite_eq_right woken] at waits ⊢
    refine ⟨held, fun d dMem source => woken ?_⟩
    simp only [waits, Bool.true_and, List.any_eq_true]
    exact ⟨d, dMem, by simpa [List.contains_iff_mem] using source⟩

/-! ## Each deadline once -/

theorem mem_freshDeadlines {g : List ArrivalItem} {ds : List Deadline} {d : Deadline}
    (mem : d ∈ freshDeadlines g ds) : d ∈ ds ∧ d.item ∉ g := by
  induction ds generalizing g with
  | nil => cases mem
  | cons x rest ih =>
    unfold freshDeadlines at mem
    split at mem
    · obtain ⟨m, f⟩ := ih mem
      exact ⟨List.mem_cons_of_mem _ m, f⟩
    · rename_i fresh
      rcases List.mem_cons.mp mem with rfl | later
      · exact ⟨List.mem_cons_self, by simpa using fresh⟩
      · obtain ⟨m, f⟩ := ih later
        exact ⟨List.mem_cons_of_mem _ m, fun inG => f (List.mem_cons_of_mem _ inG)⟩

/-- The deadlines `freshDeadlines` keeps have distinct items. -/
theorem freshDeadlines_nodup (g : List ArrivalItem) (ds : List Deadline) :
    ((freshDeadlines g ds).map (·.item)).Nodup := by
  induction ds generalizing g with
  | nil => exact List.nodup_nil
  | cons x rest ih =>
    unfold freshDeadlines
    split
    · exact ih g
    · refine List.nodup_cons.mpr ⟨fun mem => ?_, ih _⟩
      obtain ⟨d, dMem, same⟩ := List.mem_map.mp mem
      exact (mem_freshDeadlines dMem).2 (same ▸ List.mem_cons_self)

/-- Each deadline of `ds` whose item is not in `g` has its item kept, by it or by an earlier one. -/
theorem freshDeadlines_complete {g : List ArrivalItem} {ds : List Deadline} {d : Deadline} (mem : d ∈ ds)
    (fresh : d.item ∉ g) : ∃ d' ∈ freshDeadlines g ds, d'.item = d.item := by
  induction ds generalizing g with
  | nil => cases mem
  | cons x rest ih =>
    unfold freshDeadlines
    split
    · rename_i given
      rcases List.mem_cons.mp mem with rfl | later
      · exact absurd (by simpa using given) fresh
      · exact ih later fresh
    · rcases List.mem_cons.mp mem with rfl | later
      · exact ⟨d, List.mem_cons_self, rfl⟩
      · by_cases same : d.item = x.item
        · exact ⟨x, List.mem_cons_self, same.symm⟩
        · obtain ⟨d', held, its⟩ := ih (g := x.item :: g) later fun inG =>
            (List.mem_cons.mp inG).elim same fresh
          exact ⟨d', List.mem_cons_of_mem _ held, its⟩

/-- Two deadlines of one item are of one flow call and one number, so one source. -/
theorem Deadline.source_of_item {d d' : Deadline} (same : d'.item = d.item) : d'.source = d.source := by
  simp only [Deadline.item, deadlineItem, ArrivalItem.mk.injEq, Option.some.injEq, Prod.mk.injEq, true_and] at same
  simp [Deadline.source, same.1, same.2]

/-- The clock at `now` gives each deadline whose time passed by `now` and that was not given, each
once, and no other; each with the reading `now`. -/
theorem tick_gives (s : FlowDriverState) (now : Time) :
    (s.tick now).gave = s.gave ++ (s.passedAt now).map (·.item)
      ∧ (s.tick now).dueGiven = s.dueGiven ++ (s.passedAt now).map (·, some now) :=
  ⟨rfl, rfl⟩

/-- The clock gives no deadline before its time: each deadline it gives passed by its reading, and was
not given. -/
theorem tick_passed (s : FlowDriverState) (now : Time) :
    ∀ d ∈ s.passedAt now, d.time ≤ now ∧ d ∈ s.deadlines ∧ d.item ∉ s.gave := by
  intro d mem
  obtain ⟨inFilter, fresh⟩ := mem_freshDeadlines mem
  obtain ⟨held, its⟩ := List.mem_filter.mp inFilter
  exact ⟨by simpa using its, held, fresh⟩

/-- Once the time of a deadline flow code made passed, the clock gives it in the step that reads the
clock, unless it was given before. -/
theorem tick_given (s : FlowDriverState) (now : Time) {d : Deadline} (held : d ∈ s.deadlines) (passed : d.time ≤ now) :
    d.item ∈ (s.tick now).gave := by
  rw [(tick_gives s now).1, List.mem_append]
  by_cases given : d.item ∈ s.gave
  · exact .inl given
  · obtain ⟨d', mem, same⟩ := freshDeadlines_complete (g := s.gave) (ds := s.deadlines.filter fun d => decide (d.time ≤ now)) (List.mem_filter.mpr ⟨held, by simpa using passed⟩) given
    exact .inr (List.mem_map.mpr ⟨d', mem, same⟩)

/-- In the step that gives it, the clock wakes each `Arrivals` that waits with the deadline as a
source: none waits with it after the step. -/
theorem tick_wakes (s : FlowDriverState) (now : Time) {d : Deadline} (held : d ∈ s.deadlines) (passed : d.time ≤ now)
    (fresh : d.item ∉ s.gave) : ∀ b ∈ (s.tick now).arrivalsMade, b.waiting = true → d.source ∉ b.sources := by
  intro b mem waits
  obtain ⟨d', dMem, same⟩ := freshDeadlines_complete (g := s.gave) (ds := s.deadlines.filter fun d => decide (d.time ≤ now)) (List.mem_filter.mpr ⟨held, by simpa using passed⟩) fresh
  rw [← Deadline.source_of_item same]
  exact (due_wakes s (s.passedAt now) (some now) b mem waits).2 d' dMem

/-- The clock gives a deadline once: one given before is not given again. -/
theorem tick_once (s : FlowDriverState) (now : Time) {d : Deadline} (given : d.item ∈ s.gave) : d ∉ s.passedAt now :=
  fun mem => (mem_freshDeadlines mem).2 given

/-- The record gives only the deadlines an open `Arrivals` that follows its record names at its place,
with the deadline's mark, of a source of the `Arrivals` that it did not give, and none given before,
each once; and it reads no clock: each is noted with no reading. -/
theorem dueRecorded_named (s : FlowDriverState) :
    (s.dueRecorded).gave = s.gave ++ s.recalled.map (·.item)
      ∧ (s.dueRecorded).dueGiven = s.dueGiven ++ s.recalled.map (·, none)
      ∧ ∀ d ∈ s.recalled, d ∈ s.deadlines ∧ d.item ∉ s.gave ∧ ∃ a ∈ s.arrivalsMade, a.state = .«open»
          ∧ a.follows = true ∧ a.oracle[a.taken.length]? = some d.item ∧ a.markAt = some (.deadline d.number)
          ∧ d.source ∈ a.sources ∧ d.item ∉ a.taken := by
  refine ⟨rfl, rfl, fun d mem => ?_⟩
  obtain ⟨inFilter, fresh⟩ := mem_freshDeadlines mem
  obtain ⟨held, its⟩ := List.mem_filter.mp inFilter
  simp only [Bool.and_eq_true, List.any_eq_true, beq_iff_eq] at its
  obtain ⟨a, aMem, ⟨⟨⟨⟨opened, follows⟩, at_⟩, marked⟩, offers⟩⟩ := its
  rcases offers_cases offers with ⟨_, source, untaken, _⟩ | ⟨_, _, row, _⟩
  · refine ⟨held, fresh, a, aMem, opened, follows, at_, marked, ?_, untaken⟩
    simpa [Deadline.item, deadlineItem, ArrivalItem.source, Deadline.source] using source
  · simp [Deadline.item, deadlineItem] at row

/-- The record gives each deadline that an open `Arrivals` that follows its record names at its place
with its mark, of a source it did not give, and that was not given. -/
theorem dueRecorded_gives (s : FlowDriverState) {d : Deadline} (held : d ∈ s.deadlines) (fresh : d.item ∉ s.gave)
    {a : Arrivals} (aMem : a ∈ s.arrivalsMade) (opened : a.state = .«open») (follows : a.follows = true)
    (at_ : a.oracle[a.taken.length]? = some d.item) (marked : a.markAt = some (.deadline d.number))
    (source : d.source ∈ a.sources) (untaken : d.item ∉ a.taken) : d.item ∈ s.dueRecorded.gave := by
  rw [(dueRecorded_named s).1, List.mem_append]
  have offers : s.offers a d.item = true := by
    simp only [FlowDriverState.offers, Deadline.item, deadlineItem, ArrivalItem.wellFormed, Bool.and_eq_true]
    refine ⟨by simp, ?_⟩
    simp only [ArrivalItem.source, Bool.not_eq_true']
    exact ⟨by simpa [List.contains_iff_mem, Deadline.source] using source,
      by simpa [List.contains_iff_mem, Deadline.item, deadlineItem] using untaken⟩
  have inFilter : d ∈ s.deadlines.filter fun d => s.arrivalsMade.any fun a =>
      a.state == .«open» && a.follows && a.oracle[a.taken.length]? == some d.item
        && a.markAt == some (.deadline d.number) && s.offers a d.item := by
    refine List.mem_filter.mpr ⟨held, List.any_eq_true.mpr ⟨a, aMem, ?_⟩⟩
    simp [opened, follows, at_, marked, offers]
  obtain ⟨d', mem, same⟩ := freshDeadlines_complete (g := s.gave) inFilter fresh
  exact .inr (List.mem_map.mpr ⟨d', mem, same⟩)

/-! ## Never early, and once -/

/-- Every `Arrivals` of `s` is one of `t` with the same record and the same marks. -/
def OraclesKept (s t : FlowDriverState) : Prop :=
  ∀ a ∈ s.arrivalsMade, ∃ b ∈ t.arrivalsMade, b.oracle = a.oracle ∧ b.marks = a.marks

theorem OraclesKept.trans {s t u : FlowDriverState} (first : OraclesKept s t) (second : OraclesKept t u) :
    OraclesKept s u := fun a mem =>
  let ⟨b, held, o, m⟩ := first a mem
  let ⟨c, held', o', m'⟩ := second b held
  ⟨c, held', o'.trans o, m'.trans m⟩

theorem Keeps.oraclesKept {s t : FlowDriverState} (keeps : Keeps s t) : OraclesKept s t := fun a mem => by
  obtain ⟨b, held, same⟩ := core_mem keeps.cores.symm mem
  obtain ⟨_, _, _, _, _, oracle, _, marks⟩ := core_eq same
  exact ⟨b, held, oracle, marks⟩

theorem OraclesKept.map {s t : FlowDriverState} (g : Arrivals → Arrivals)
    (keeps : ∀ b, (g b).oracle = b.oracle ∧ (g b).marks = b.marks) (made : t.arrivalsMade = s.arrivalsMade.map g) :
    OraclesKept s t := fun a mem =>
  ⟨g a, by rw [made]; exact List.mem_map_of_mem mem, (keeps a).1, (keeps a).2⟩

theorem setArrivals_kept (s : FlowDriverState) (id : Nat) (change : Arrivals → Arrivals)
    (keeps : ∀ b, (change b).oracle = b.oracle ∧ (change b).marks = b.marks) : OraclesKept s (s.setArrivals id change) :=
  OraclesKept.map (fun b => if b.id == id then change b else b) (fun b => by split <;> simp [keeps]) rfl

/-- A call of flow code on an `Arrivals` gives nothing, notes no deadline given, and keeps every
`Arrivals` with its record. -/
theorem addSource_due (s : FlowDriverState) (id : Nat) (source : ArrivalSource) :
    (s.addSource id source).gave = s.gave ∧ (s.addSource id source).dueGiven = s.dueGiven
      ∧ OraclesKept s (s.addSource id source) := by
  rcases addSource_cases s id source with eq | ⟨a, key, _, _, _, _, ⟨_, eq⟩ | ⟨_, eq⟩⟩ <;> rw [eq]
  · exact ⟨rfl, rfl, fun a mem => ⟨a, mem, rfl, rfl⟩⟩
  · have quiet := (ownWaited_quiet (s.setArrivals id fun b => { b with sources := b.sources ++ [source], waiting := false })
      (some a.call) key).trans (enqueue_quiet _ key)
    exact ⟨quiet.sameGave, quiet.dueGiven,
      (setArrivals_kept s id (fun b => { b with sources := b.sources ++ [source], waiting := false })
        fun _ => ⟨rfl, rfl⟩).trans quiet.toKeeps.oraclesKept⟩
  · exact ⟨rfl, rfl, setArrivals_kept s id _ fun _ => ⟨rfl, rfl⟩⟩

theorem arrivals_due (s : FlowDriverState) (call : FlowCallPath) (oracle : List ArrivalItem)
    (marks : List (Option ArrivalMark)) (sources : List ArrivalSource) :
    (s.arrivals call oracle marks sources).1.gave = s.gave ∧ (s.arrivals call oracle marks sources).1.dueGiven = s.dueGiven
      ∧ OraclesKept s (s.arrivals call oracle marks sources).1 := by
  rcases arrivals_cases s call oracle marks sources with ⟨eq, _⟩ | ⟨found, _, eq⟩ <;> rw [eq]
  · exact ⟨rfl, rfl, fun a mem => ⟨a, mem, rfl, rfl⟩⟩
  · have each : ∀ (srcs : List ArrivalSource) (t : FlowDriverState),
        (srcs.foldl (fun t source => t.addSource s.arrivalsIds source) t).gave = t.gave
          ∧ (srcs.foldl (fun t source => t.addSource s.arrivalsIds source) t).dueGiven = t.dueGiven
          ∧ OraclesKept t (srcs.foldl (fun t source => t.addSource s.arrivalsIds source) t) := by
      intro srcs
      induction srcs with
      | nil => intro t; exact ⟨rfl, rfl, fun a mem => ⟨a, mem, rfl, rfl⟩⟩
      | cons source rest ih =>
        intro t
        obtain ⟨g₁, d₁, k₁⟩ := addSource_due t s.arrivalsIds source
        obtain ⟨g₂, d₂, k₂⟩ := ih (t.addSource s.arrivalsIds source)
        exact ⟨g₂.trans g₁, d₂.trans d₁, k₁.trans k₂⟩
    obtain ⟨g, d, k⟩ := each sources (s.openArrivals call oracle marks found.arrivals)
    refine ⟨g, d, OraclesKept.trans (fun a mem => ⟨a, ?_, rfl, rfl⟩) k⟩
    exact List.mem_append_left _ mem

theorem nextArrival_due (s : FlowDriverState) (env : ArrivalsEnv) (call : FlowCallPath) (id : Nat) :
    (s.nextArrival env call id).1.gave = s.gave ∧ (s.nextArrival env call id).1.dueGiven = s.dueGiven
      ∧ OraclesKept s (s.nextArrival env call id).1 := by
  obtain ⟨_, _, _, _, eq⟩ := nextArrival_advanced s env call id
  obtain ⟨g, keeps, madeIs⟩ := nextArrival_made s env call id
  refine ⟨by rw [eq], by rw [eq], OraclesKept.map g (fun b => ⟨(keeps b).2.2.2.2.1, (keeps b).2.2.2.2.2⟩) madeIs⟩

/-- What holds of the deadlines given in every record the driver reaches. The deadline items given
to the flow code are, in their order, those of the deadlines given (`dueGiven`), each once; a
deadline given at a reading of the clock passed by that reading; and one given with no reading is
named, at a place of the record of an `Arrivals`, with the deadline's mark. -/
structure DueHolds (s : FlowDriverState) : Prop where
  given : s.gave.filter (·.deadline.isSome) = s.dueGiven.map (·.1.item)
  once : (s.dueGiven.map (·.1.item)).Nodup
  passed : ∀ e ∈ s.dueGiven, ∀ now, e.2 = some now → e.1.time ≤ now
  named : ∀ e ∈ s.dueGiven, e.2 = none → ∃ a ∈ s.arrivalsMade, ∃ k : Nat, a.oracle[k]? = some e.1.item
    ∧ (a.marks[k]?).join = some (ArrivalMark.deadline e.1.number)

/-- A call that gives only items that are no deadline, notes no deadline given, and keeps every
`Arrivals` with its record keeps it holding. -/
theorem DueHolds.step {s t : FlowDriverState} (h : DueHolds s) (more : List ArrivalItem) (gave : t.gave = s.gave ++ more)
    (untimed : ∀ x ∈ more, x.deadline = none) (due : t.dueGiven = s.dueGiven) (kept : OraclesKept s t) : DueHolds t := by
  refine ⟨?_, by rw [due]; exact h.once, by rw [due]; exact h.passed, fun e mem none => ?_⟩
  · rw [gave, List.filter_append, due, ← h.given]
    have empty : more.filter (·.deadline.isSome) = [] :=
      List.filter_eq_nil_iff.mpr fun x mem => by simp [untimed x mem]
    rw [empty, List.append_nil]
  · rw [due] at mem
    obtain ⟨a, held, k, at_, marked⟩ := h.named e mem none
    obtain ⟨b, bHeld, oracle, marks⟩ := kept a held
    exact ⟨b, bHeld, k, by rw [oracle]; exact at_, by rw [marks]; exact marked⟩

theorem DueHolds.quiet {s t : FlowDriverState} (h : DueHolds s) (quiet : Quiet s t) : DueHolds t :=
  h.step [] (by rw [quiet.sameGave, List.append_nil]) nofun quiet.dueGiven quiet.toKeeps.oraclesKept

theorem DueHolds.raiseAsks {s : FlowDriverState} (h : DueHolds s) (key : Key) (count : Nat) :
    DueHolds (s.raiseAsks key count) := by
  by_cases fewer : count ≤ s.asksGivenOf key
  · exact h.step [] (by simp [FlowDriverState.raiseAsks, fewer]) nofun rfl (raiseAsks_keeps s key count).oraclesKept
  · refine h.step (askItems key (s.asksGivenOf key) (count - s.asksGivenOf key))
      (by simp only [FlowDriverState.raiseAsks, fewer, ↓reduceIte]) (fun x mem => ?_) rfl
      (raiseAsks_keeps s key count).oraclesKept
    obtain ⟨n, _, rfl⟩ := List.mem_map.mp mem
    rfl

theorem DueHolds.give {s : FlowDriverState} (h : DueHolds s) : DueHolds s.give.1 := by
  have giveRow : ∀ (t : FlowDriverState) (key : Key), DueHolds t → DueHolds (t.giveRow key) := fun t key ht =>
    ht.step [{ key := key, row := some (t.rowsGiven key) }] rfl (by simp) rfl (giveRow_keeps t key).oraclesKept
  rcases give_cases s with ⟨key, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨result, _, _, _, _, eq⟩ | ⟨result, _, _, _, eq⟩
    <;> rw [eq]
  · exact giveRow _ key (h.quiet (Quiet.same (s := s) (t := { s with emittedKept := rest }) rfl rfl rfl rfl (fun _ => rfl)
      rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)))
  · exact h
  · exact giveRow _ result.key h
  · have hq := h.quiet (takeNext_quiet s)
    have gotDue : ∃ more, (s.takeNext.got result).gave = s.takeNext.gave ++ more
        ∧ (∀ x ∈ more, x.deadline = none) ∧ (s.takeNext.got result).dueGiven = s.takeNext.dueGiven := by
      unfold FlowDriverState.got
      split
      · exact ⟨[], by rw [List.append_nil], nofun, rfl⟩
      · exact ⟨[{ key := result.key }], rfl, by simp, rfl⟩
    obtain ⟨more, g, u, d⟩ := gotDue
    exact hq.step more g u d (got_keeps _ result).oraclesKept

/-- A give of deadlines that were not given, each once, keeps it holding, with the reading it notes:
past each deadline's time, or, with none, each named by the record of an `Arrivals`. -/
theorem DueHolds.due {s : FlowDriverState} (h : DueHolds s) (ds : List Deadline) (reading : Option Time)
    (fresh : ∀ d ∈ ds, d.item ∉ s.gave) (once : (ds.map (·.item)).Nodup)
    (passed : ∀ now, reading = some now → ∀ d ∈ ds, d.time ≤ now)
    (named : reading = none → ∀ d ∈ ds, ∃ a ∈ s.arrivalsMade, ∃ k : Nat, a.oracle[k]? = some d.item
      ∧ (a.marks[k]?).join = some (ArrivalMark.deadline d.number)) : DueHolds (s.due ds reading) := by
  have kept := (due_keeps s ds reading).oraclesKept
  refine ⟨?_, ?_, fun e mem now is => ?_, fun e mem none => ?_⟩
  · show (s.gave ++ ds.map (·.item)).filter (·.deadline.isSome) = (s.dueGiven ++ ds.map (·, reading)).map (·.1.item)
    rw [List.filter_append, h.given, List.map_append, List.map_map]
    congr 1
    rw [List.filter_eq_self.mpr (fun x mem => by obtain ⟨d, _, rfl⟩ := List.mem_map.mp mem; rfl)]
    rfl
  · show ((s.dueGiven ++ ds.map (·, reading)).map (·.1.item)).Nodup
    rw [List.map_append, List.map_map, List.nodup_append]
    refine ⟨h.once, by simpa [Function.comp_def] using once, fun x old y new same => ?_⟩
    have inGave : x ∈ s.gave := by
      have : x ∈ s.gave.filter (·.deadline.isSome) := by rw [h.given]; exact old
      exact (List.mem_filter.mp this).1
    obtain ⟨d, dMem, rfl⟩ := List.mem_map.mp new
    have its : x = d.item := same
    exact fresh d dMem (its ▸ inGave)
  · rcases List.mem_append.mp mem with old | new
    · exact h.passed e old now is
    · obtain ⟨d, dMem, rfl⟩ := List.mem_map.mp new
      exact passed now is d dMem
  · rcases List.mem_append.mp mem with old | new
    · obtain ⟨a, held, k, at_, marked⟩ := h.named e old none
      obtain ⟨b, bHeld, oracle, marks⟩ := kept a held
      exact ⟨b, bHeld, k, by rw [oracle]; exact at_, by rw [marks]; exact marked⟩
    · obtain ⟨d, dMem, rfl⟩ := List.mem_map.mp new
      obtain ⟨a, held, k, at_, marked⟩ := named none d dMem
      obtain ⟨b, bHeld, oracle, marks⟩ := kept a held
      exact ⟨b, bHeld, k, by rw [oracle]; exact at_, by rw [marks]; exact marked⟩

/-- In every record the driver reaches, the deadline items given to the flow code are those of the
deadlines given, each once; the clock gave each it gave at a reading at or past its time; and the
record of an `Arrivals` named each the records gave, with its mark: no deadline arrives before its
time unless a record says so, and none arrives twice. -/
theorem Reachable.dueHolds {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) : DueHolds s := by
  induction h with
  | start => exact ⟨rfl, List.nodup_nil, nofun, nofun⟩
  | createTop _ ih => exact ih.quiet (create_quiet _ none)
  | create up _ _ ih => exact ih.quiet (create_quiet _ _)
  | add call key cancellable _ ih => exact ih.quiet (add_quiet _ call key cancellable)
  | wait call key _ ih => exact ih.quiet (wait_quiet _ call key)
  | waited call stop past _ ih => exact ih.quiet (waited_quiet _ call stop past)
  | @followUp s result _ ih =>
    obtain ⟨t, quiet, eq⟩ := followUp_kept replay s result
    rw [eq]
    exact (ih.quiet quiet).raiseAsks _ _
  | give _ ih => exact ih.give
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
  | @arrivals s call oracle marks sources _ ih =>
    obtain ⟨g, d, k⟩ := arrivals_due s call oracle marks sources
    exact ih.step [] (by rw [g, List.append_nil]) nofun d k
  | @addSource s id source _ ih =>
    obtain ⟨g, d, k⟩ := addSource_due s id source
    exact ih.step [] (by rw [g, List.append_nil]) nofun d k
  | @nextArrival s env call id _ ih =>
    obtain ⟨g, d, k⟩ := nextArrival_due s env call id
    exact ih.step [] (by rw [g, List.append_nil]) nofun d k
  | closeArrivals id _ ih => exact ih.quiet (closeArrivals_quiet _ id)
  | started key _ ih => exact ih.quiet (started_quiet _ key)
  | @asked s key _ ih =>
    rw [asked_eq]
    split
    · exact ih.quiet (AsksOnly.quiet rfl)
    · exact (ih.raiseAsks key _).quiet (AsksOnly.quiet rfl)
  | iterateAsks call key _ ih => exact ih.quiet (AsksOnly.quiet (iterateAsks_only _ call key))
  | nextAsk call id _ ih => exact ih.quiet (AsksOnly.quiet (nextAsk_only _ call id))
  | closeAsks id _ ih => exact ih.quiet (AsksOnly.quiet (closeAsks_only _ id))
  | answer key number _ ih => exact ih.quiet (AsksOnly.quiet (answer_only _ key number))
  | awaitOutcome call handle key known _ ih =>
    exact ih.quiet (OutcomesOnly.quiet (awaitOutcome_only _ call handle key known))
  | @decided s handles known _ ih =>
    refine ih.step (s.freshOutcomes known) rfl (fun x mem => ?_) rfl (decided_keeps s handles known).oraclesKept
    obtain ⟨inMap, _⟩ := List.mem_filter.mp mem
    obtain ⟨o, _, rfl⟩ := List.mem_map.mp inMap
    rfl
  | deadline call time fresh _ ih => exact ih.quiet (deadline_quiet _ call time fresh)
  | @tick s now _ ih =>
    refine ih.due (s.passedAt now) (some now) (fun d mem => (tick_passed s now d mem).2.2)
      (freshDeadlines_nodup _ _) (fun now' is d mem => ?_) (fun none => nomatch none)
    cases is
    exact (tick_passed s now d mem).1
  | @dueRecorded s _ ih =>
    refine ih.due s.recalled none (fun d mem => ((dueRecorded_named s).2.2 d mem).2.1) (freshDeadlines_nodup _ _)
      (fun _ is => nomatch is) (fun _ d mem => ?_)
    obtain ⟨_, _, a, held, _, _, at_, marked, _⟩ := (dueRecorded_named s).2.2 d mem
    exact ⟨a, held, a.taken.length, at_, marked⟩

end FlowDriverState

/-- info: 'Contraagent.FlowDriverState.tick_wakes' depends on axioms: [propext, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.tick_wakes

/-- info: 'Contraagent.FlowDriverState.Reachable.dueHolds' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.dueHolds

/-- info: 'Contraagent.FlowDriverState.dueRecorded_named' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.dueRecorded_named

end Contraagent
