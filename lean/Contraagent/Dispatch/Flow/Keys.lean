import Contraagent.Dispatch.Flow.Reachable

/-!
# Each task goes to the queue once, and a wait for a task is not closed

The driver gives the queue a key once, whatever the flow code does with it: creates its
task twice, waits for it in several flow calls, or names it again after its result was
given (`Reachable.sent_once`). A key it cancels on the queue is one it gave the queue
(`Reachable.cancels_sent`).

`open` holds the keys the driver queued whose result it did not give yet, and each wait
that goes on is for one of them. So when the driver closes the flow calls that nothing
will answer (`closeStuck`), no flow call waits for a task, and every task the driver
queued has given its result (`Reachable.stuck_waits_for_no_task`): what it closes waits
for something else, which no task answers.

Every function keeps what the driver gave the queue and cancelled on it, adds to each at
its head, and keeps the queue attached once it is (`Grows`: `add_grows`, `give_grows` and
one such theorem for each function). Only `add` gives the queue a key it was not given
before, of a key the driver did not queue and whose result it did not give (`add_sent`):
`wait` and `iterate` give it none for a key the driver queued (`wait_sent`, `iterate_sent`),
and every other function leaves what it gave as it was (`give_sent`, `followUp_sent` and one
such theorem for each function).
-/

namespace Contraagent

namespace FlowDriverState

/-- The driver's keys agree: each key was queued once and is with the queue or waits for
it, in that order; `open` is the keys queued with no result given; and each wait, each
creator and each cancel is of such a key. -/
structure KeysOnce (s : FlowDriverState) : Prop where
  once : s.queuedKeys.Nodup
  sent : s.sent.reverse ++ s.outbox = s.queuedKeys
  attached : s.attached = true → s.outbox = []
  unattached : s.attached = false → s.cancels = []
  opened : s.«open» = s.queuedKeys.filter fun key => !s.isDone key
  waits : ∀ waiter ∈ s.waiters, waiter.1 ∈ s.«open»
  creators : ∀ creator ∈ s.creators, creator.1 ∈ s.«open»
  cancels : ∀ key ∈ s.cancels ++ s.toCancel, key ∈ s.queuedKeys

/-- A record that differs only in what the keys do not read. -/
theorem KeysOnce.congr {s s' : FlowDriverState} (h : KeysOnce s) (queuedKeys : s'.queuedKeys = s.queuedKeys)
    (sent : s'.sent = s.sent) (outbox : s'.outbox = s.outbox) (attached : s'.attached = s.attached)
    (cancels : s'.cancels = s.cancels) (toCancel : s'.toCancel = s.toCancel) (opened : s'.«open» = s.«open»)
    (done : s'.done = s.done) (waiters : ∀ waiter ∈ s'.waiters, waiter ∈ s.waiters)
    (creators : ∀ creator ∈ s'.creators, creator ∈ s.creators) : KeysOnce s' := by
  have isDone : ∀ key, s'.isDone key = s.isDone key := fun key => by simp [FlowDriverState.isDone, done]
  refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩
  · rw [queuedKeys]; exact h.once
  · rw [sent, outbox, queuedKeys]; exact h.sent
  · rw [attached, outbox]; exact h.attached
  · rw [attached, cancels]; exact h.unattached
  · rw [opened, queuedKeys, h.opened]; exact List.filter_congr fun key _ => by rw [isDone]
  · intro waiter mem; rw [opened]; exact h.waits waiter (waiters waiter mem)
  · intro creator mem; rw [opened]; exact h.creators creator (creators creator mem)
  · rw [cancels, toCancel, queuedKeys]; exact h.cancels

theorem open_queued {s : FlowDriverState} (h : KeysOnce s) {key : Key} (mem : key ∈ s.«open») :
    key ∈ s.queuedKeys ∧ s.isDone key = false := by
  rw [h.opened, List.mem_filter] at mem
  exact ⟨mem.1, by simpa using mem.2⟩

/-! ## Giving a task to the queue -/

/-- What `enqueue` does: nothing for a key that was queued or has its result given; else
the key is queued and open, and goes to the queue, or waits for it. -/
theorem enqueue_cases (s : FlowDriverState) (key : Key) :
    (s.enqueue key = s ∧ (key ∈ s.queuedKeys ∨ s.isDone key = true))
      ∨ (key ∉ s.queuedKeys ∧ s.isDone key = false ∧ s.attached = true
          ∧ s.enqueue key = { s with queuedKeys := s.queuedKeys ++ [key], «open» := s.«open» ++ [key], sent := key :: s.sent })
      ∨ (key ∉ s.queuedKeys ∧ s.isDone key = false ∧ s.attached = false
          ∧ s.enqueue key
            = { s with queuedKeys := s.queuedKeys ++ [key], «open» := s.«open» ++ [key], outbox := s.outbox ++ [key] }) := by
  unfold FlowDriverState.enqueue
  by_cases queued : key ∈ s.queuedKeys
  · exact Or.inl ⟨by simp [queued], Or.inl queued⟩
  · by_cases given : s.isDone key = true
    · exact Or.inl ⟨by simp [given], Or.inr given⟩
    · have undone : s.isDone key = false := by simpa using given
      by_cases attached : s.attached = true
      · exact Or.inr (Or.inl ⟨queued, undone, attached, by simp [queued, undone, attached]⟩)
      · have loose : s.attached = false := by simpa using attached
        exact Or.inr (Or.inr ⟨queued, undone, loose, by simp [queued, undone, loose]⟩)

theorem enqueue_same (s : FlowDriverState) (key : Key) :
    (s.enqueue key).done = s.done ∧ (s.enqueue key).waiters = s.waiters ∧ (s.enqueue key).creators = s.creators
      ∧ (s.enqueue key).calls = s.calls ∧ (s.enqueue key).running = s.running ∧ (s.enqueue key).tops = s.tops := by
  rcases enqueue_cases s key with ⟨eq, _⟩ | ⟨_, _, _, eq⟩ | ⟨_, _, _, eq⟩ <;> rw [eq] <;> simp

/-- A key the driver gives the queue stays open, and a key with no result given is open
once the driver was asked to queue it. -/
theorem enqueue_open {s : FlowDriverState} (h : KeysOnce s) (key : Key) :
    (∀ other ∈ s.«open», other ∈ (s.enqueue key).«open») ∧ (s.isDone key = false → key ∈ (s.enqueue key).«open») := by
  rcases enqueue_cases s key with ⟨eq, known⟩ | ⟨_, _, _, eq⟩ | ⟨_, _, _, eq⟩ <;> rw [eq]
  · refine ⟨fun _ mem => mem, fun fresh => ?_⟩
    rw [h.opened, List.mem_filter]
    rcases known with queued | given
    · exact ⟨queued, by simp [fresh]⟩
    · rw [fresh] at given; cases given
  · exact ⟨fun other mem => List.mem_append_left _ mem, fun _ => by simp⟩
  · exact ⟨fun other mem => List.mem_append_left _ mem, fun _ => by simp⟩

/-- As `KeysOnce`, between the two steps of `add` and of `wait`: a wait or a creator may be
of `key` before it is queued, when no result of it was given. -/
structure KeysBefore (key : Key) (s : FlowDriverState) : Prop where
  once : s.queuedKeys.Nodup
  sent : s.sent.reverse ++ s.outbox = s.queuedKeys
  attached : s.attached = true → s.outbox = []
  unattached : s.attached = false → s.cancels = []
  opened : s.«open» = s.queuedKeys.filter fun key => !s.isDone key
  waits : ∀ waiter ∈ s.waiters, waiter.1 ∈ s.«open» ∨ (waiter.1 = key ∧ s.isDone key = false)
  creators : ∀ creator ∈ s.creators, creator.1 ∈ s.«open» ∨ (creator.1 = key ∧ s.isDone key = false)
  cancels : ∀ key ∈ s.cancels ++ s.toCancel, key ∈ s.queuedKeys

theorem KeysOnce.before {s : FlowDriverState} (h : KeysOnce s) (key : Key) : KeysBefore key s :=
  ⟨h.once, h.sent, h.attached, h.unattached, h.opened, fun waiter mem => Or.inl (h.waits waiter mem),
    fun creator mem => Or.inl (h.creators creator mem), h.cancels⟩

theorem KeysBefore.enqueue {s : FlowDriverState} {key : Key} (h : KeysBefore key s) : KeysOnce (s.enqueue key) := by
  have fresh_once : key ∉ s.queuedKeys → (s.queuedKeys ++ [key]).Nodup := fun fresh =>
    List.nodup_append.mpr ⟨h.once, by simp, fun a mem b other => by
      simp only [List.mem_singleton] at other; subst other; exact fun same => fresh (same ▸ mem)⟩
  have fresh_open : s.isDone key = false →
      s.«open» ++ [key] = (s.queuedKeys ++ [key]).filter fun other => !s.isDone other := fun undone => by
    rw [List.filter_append, ← h.opened]; simp [undone]
  have later : ∀ other : Key, other ∈ s.«open» ∨ (other = key ∧ s.isDone key = false) → other ∈ s.«open» ++ [key] :=
    fun other mem => mem.elim (List.mem_append_left _) fun new => by simp [new.1]
  rcases enqueue_cases s key with ⟨eq, known⟩ | ⟨fresh, undone, attached, eq⟩ | ⟨fresh, undone, attached, eq⟩ <;> rw [eq]
  · have kept : ∀ other : Key, other ∈ s.«open» ∨ (other = key ∧ s.isDone key = false) → other ∈ s.«open» := by
      intro other mem
      rcases mem with mem | ⟨same, undone⟩
      · exact mem
      · rw [same, h.opened, List.mem_filter]
        rcases known with queued | given
        · exact ⟨queued, by simp [undone]⟩
        · rw [undone] at given; cases given
    exact ⟨h.once, h.sent, h.attached, h.unattached, h.opened, fun waiter mem => kept _ (h.waits waiter mem),
      fun creator mem => kept _ (h.creators creator mem), h.cancels⟩
  · refine ⟨fresh_once fresh, ?_, fun _ => h.attached attached, ?_, fresh_open undone, ?_, ?_, ?_⟩
    · have sent := h.sent
      rw [h.attached attached] at sent ⊢
      simp only [List.reverse_cons, List.append_nil] at sent ⊢
      rw [sent]
    · intro loose; rw [attached] at loose; cases loose
    · exact fun waiter mem => later _ (h.waits waiter mem)
    · exact fun creator mem => later _ (h.creators creator mem)
    · exact fun other mem => List.mem_append_left _ (h.cancels other mem)
  · refine ⟨fresh_once fresh, ?_, ?_, fun _ => h.unattached attached, fresh_open undone, ?_, ?_, ?_⟩
    · show s.sent.reverse ++ (s.outbox ++ [key]) = s.queuedKeys ++ [key]
      rw [← List.append_assoc, h.sent]
    · intro tied; rw [attached] at tied; cases tied
    · exact fun waiter mem => later _ (h.waits waiter mem)
    · exact fun creator mem => later _ (h.creators creator mem)
    · exact fun other mem => List.mem_append_left _ (h.cancels other mem)

/-! ## The calls keep the keys -/

theorem KeysOnce.setCall {s : FlowDriverState} (h : KeysOnce s) (path : FlowCallPath) (change : FlowCall → FlowCall) :
    KeysOnce (s.setCall path change) :=
  h.congr rfl rfl rfl rfl rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)

theorem KeysOnce.create {s : FlowDriverState} (h : KeysOnce s) (parent : Option FlowCallPath) :
    KeysOnce (s.create parent).1 := by
  cases parent <;> exact h.congr rfl rfl rfl rfl rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)

theorem KeysOnce.add {s : FlowDriverState} (h : KeysOnce s) (call : Option FlowCallPath) (key : Key)
    (cancellable : Bool) : KeysOnce (s.add call key cancellable) := by
  unfold FlowDriverState.add
  refine KeysBefore.enqueue ?_
  unfold FlowDriverState.created
  cases call with
  | none => exact h.before key
  | some path =>
    by_cases fresh : (cancellable && !s.isDone key && !s.creators.any (·.1 == key)) = true
    · simp only [fresh, ↓reduceIte]
      have undone : s.isDone key = false := by
        simp only [Bool.and_eq_true, Bool.not_eq_true'] at fresh
        exact fresh.1.2
      refine ⟨h.once, h.sent, h.attached, h.unattached, h.opened, fun waiter mem => Or.inl (h.waits waiter mem), ?_, h.cancels⟩
      intro creator mem
      rcases List.mem_append.mp mem with old | new
      · exact Or.inl (h.creators creator old)
      · simp only [List.mem_singleton] at new
        exact Or.inr ⟨by rw [new], undone⟩
    · simp only [fresh, Bool.false_eq_true, ↓reduceIte]
      exact h.before key

theorem KeysOnce.ownWaited {s : FlowDriverState} (h : KeysOnce s) (call : Option FlowCallPath) (key : Key) :
    KeysOnce (s.ownWaited call key) := by
  unfold FlowDriverState.ownWaited
  cases call with
  | none => exact h
  | some path =>
    by_cases created : s.creators.any (·.1 == key) = true
    · simp only [created, ↓reduceIte]; exact h.setCall _ _
    · simp only [created, Bool.false_eq_true, ↓reduceIte]; exact h

theorem KeysOnce.wait {s : FlowDriverState} (h : KeysOnce s) (call : Option FlowCallPath) (key : Key) :
    KeysOnce (s.wait call key).1 := by
  unfold FlowDriverState.wait
  have base := h.ownWaited call key
  by_cases given : (s.ownWaited call key).isDone key = true
  · simp only [given, ↓reduceIte]; exact base
  · simp only [given, Bool.false_eq_true, ↓reduceIte]
    have undone : (s.ownWaited call key).isDone key = false := by simpa using given
    refine KeysBefore.enqueue ?_
    unfold FlowDriverState.waiting
    cases call with
    | none => exact base.before key
    | some path =>
      refine ⟨base.once, base.sent, base.attached, base.unattached, base.opened, ?_,
        fun creator mem => Or.inl (base.creators creator mem), base.cancels⟩
      intro waiter mem
      rcases List.mem_append.mp mem with old | new
      · exact Or.inl (base.waits waiter old)
      · simp only [List.mem_singleton] at new
        exact Or.inr ⟨by rw [new], undone⟩

theorem KeysOnce.waited {s : FlowDriverState} (h : KeysOnce s) (call : Option FlowCallPath) (stop : Stop)
    (past : Bool) : KeysOnce (s.waited call stop past).1 := by
  unfold FlowDriverState.waited
  cases call with
  | none => exact h
  | some path =>
    by_cases closes : (stop == Stop.deferred && past) = true
    · simp only [closes, ↓reduceIte]; exact h.setCall _ _
    · simp only [closes, Bool.false_eq_true, ↓reduceIte]; exact h

theorem KeysOnce.followUp (replay : List (Key × Nat)) {s : FlowDriverState} (h : KeysOnce s) (result : FlowResult) :
    KeysOnce (FlowDriverState.followUp replay s result) := by
  unfold FlowDriverState.followUp
  split <;> exact h.congr rfl rfl rfl rfl rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)

theorem KeysOnce.takeNext {s : FlowDriverState} (h : KeysOnce s) : KeysOnce s.takeNext := by
  unfold FlowDriverState.takeNext
  split <;> exact h.congr rfl rfl rfl rfl rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)

/-- Once a result of a key was given, the key is done, and every other key is as it was. -/
theorem any_done_got (done : List FlowResult) (result : FlowResult) (key : Key) :
    (done.filter (·.key != result.key) ++ [result]).any (·.key == key)
      = (done.any (·.key == key) || key == result.key) := by
  induction done with
  | nil =>
    by_cases same : key = result.key
    · simp [same]
    · have other : (result.key == key) = false := by simpa using fun eq : result.key = key => same eq.symm
      have differs : (key == result.key) = false := by simpa using same
      simp [other, differs]
  | cons first rest ih =>
    rw [List.filter_cons]
    by_cases its : first.key = result.key
    · have gone : (first.key != result.key) = false := by simp [its]
      simp only [gone, Bool.false_eq_true, ↓reduceIte, List.any_cons]
      rw [ih]
      by_cases same : key = result.key
      · simp [same]
      · have other : (first.key == key) = false := by
          rw [its]; simpa using fun eq : result.key = key => same eq.symm
        simp [other]
    · have keep : (first.key != result.key) = true := by simpa using its
      simp only [keep, ↓reduceIte, List.cons_append, List.any_cons]
      rw [ih, Bool.or_assoc]

theorem KeysOnce.got {s : FlowDriverState} (h : KeysOnce s) (result : FlowResult) : KeysOnce (s.got result) := by
  unfold FlowDriverState.got
  by_cases duplicate : (result.stop == Stop.duplicateKey) = true
  · simp only [duplicate, ↓reduceIte]
    exact h.congr rfl rfl rfl rfl rfl rfl rfl rfl (fun _ mem => (List.mem_filter.mp mem).1) (fun _ mem => mem)
  · simp only [duplicate, Bool.false_eq_true, ↓reduceIte]
    refine ⟨h.once, h.sent, h.attached, h.unattached, ?_, ?_, ?_, h.cancels⟩
    · show s.«open».filter (· != result.key)
        = s.queuedKeys.filter fun key => !(s.done.filter (·.key != result.key) ++ [result]).any (·.key == key)
      rw [h.opened, List.filter_filter]
      refine List.filter_congr fun key _ => ?_
      rw [any_done_got]
      simp only [FlowDriverState.isDone]
      cases s.done.any (·.key == key) <;> cases same : (key == result.key) <;> simp [bne, same]
    · intro waiter mem
      have old := List.mem_filter.mp mem
      exact List.mem_filter.mpr ⟨h.waits waiter old.1, old.2⟩
    · intro creator mem
      have old := List.mem_filter.mp mem
      exact List.mem_filter.mpr ⟨h.creators creator old.1, old.2⟩

theorem KeysOnce.giveRow {s : FlowDriverState} (h : KeysOnce s) (key : Key) : KeysOnce (s.giveRow key) :=
  h.congr rfl rfl rfl rfl rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)

/-- What `give` does: it gives the first row kept; with none, nothing when no result is
kept; else a row of the next result's key, while the key has rows not given and its result
was not given before; else the next result. -/
theorem give_cases (s : FlowDriverState) :
    (∃ key rest, s.emittedKept = key :: rest
        ∧ s.give = (({ s with emittedKept := rest } : FlowDriverState).giveRow key, some key))
      ∨ (s.emittedKept = [] ∧ s.next = none ∧ s.give = (s, none))
      ∨ (∃ result, s.emittedKept = [] ∧ s.next = some result ∧ s.isDone result.key = false
          ∧ s.rowsGiven result.key < result.emitted ∧ s.give = (s.giveRow result.key, some result.key))
      ∨ (∃ result, s.emittedKept = [] ∧ s.next = some result
          ∧ (s.isDone result.key = true ∨ result.emitted ≤ s.rowsGiven result.key)
          ∧ s.give = (s.takeNext.got result, some result.key)) := by
  unfold FlowDriverState.give
  cases kept : s.emittedKept with
  | cons key rest => exact Or.inl ⟨key, rest, rfl, rfl⟩
  | nil =>
    cases next : s.next with
    | none => exact Or.inr (Or.inl ⟨rfl, rfl, rfl⟩)
    | some result =>
      by_cases rows : (!s.isDone result.key && decide (s.rowsGiven result.key < result.emitted)) = true
      · simp only [Bool.and_eq_true, Bool.not_eq_true', decide_eq_true_eq] at rows
        refine Or.inr (Or.inr (Or.inl ⟨result, rfl, rfl, rows.1, rows.2, ?_⟩))
        simp [rows.1, rows.2]
      · refine Or.inr (Or.inr (Or.inr ⟨result, rfl, rfl, ?_, ?_⟩))
        · simp only [Bool.and_eq_true, Bool.not_eq_true', decide_eq_true_eq, not_and, Nat.not_lt] at rows
          cases done : s.isDone result.key
          · exact Or.inr (rows done)
          · exact Or.inl rfl
        · simp only [Bool.and_eq_true, Bool.not_eq_true', decide_eq_true_eq, not_and] at rows
          cases done : s.isDone result.key
          · simp [done, rows done]
          · simp [done]

theorem KeysOnce.give {s : FlowDriverState} (h : KeysOnce s) : KeysOnce s.give.1 := by
  rcases give_cases s with ⟨key, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨_, _, _, _, _, eq⟩ | ⟨_, _, _, _, eq⟩ <;> rw [eq]
  · have taken : KeysOnce ({ s with emittedKept := rest } : FlowDriverState) :=
      h.congr rfl rfl rfl rfl rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)
    exact taken.giveRow key
  · exact h
  · exact h.giveRow _
  · exact h.takeNext.got _

theorem KeysOnce.cancelled {s : FlowDriverState} (h : KeysOnce s) (call : FlowCallPath) : KeysOnce (s.cancelled call) :=
  h.congr rfl rfl rfl rfl rfl rfl rfl rfl (fun _ mem => (List.mem_filter.mp mem).1) (fun _ mem => mem)

theorem lookup_mem {α : Type} (key : Key) (value : α) (entries : List (Key × α))
    (found : entries.lookup key = some value) : (key, value) ∈ entries := by
  obtain ⟨before, after, eq, _⟩ := List.lookup_eq_some_iff.mp found
  rw [eq]; simp

/-- What `cancelTask` does: the key loses its creator, and is cancelled on the queue, or
waits for the queue to be cancelled. -/
theorem cancelTask_cases (s : FlowDriverState) (key : Key) :
    (s.attached = true
        ∧ s.cancelTask key = { s with creators := s.creators.filter (·.1 != key), cancels := key :: s.cancels })
      ∨ (s.attached = false
        ∧ s.cancelTask key = { s with creators := s.creators.filter (·.1 != key), toCancel := s.toCancel ++ [key] }) := by
  by_cases attached : s.attached = true
  · exact Or.inl ⟨attached, by simp [FlowDriverState.cancelTask, attached]⟩
  · have loose : s.attached = false := by simpa using attached
    exact Or.inr ⟨loose, by simp [FlowDriverState.cancelTask, loose]⟩

/-- What `cancelUnwaited` does: nothing, or the key has a creator, loses it, and is cancelled
on the queue, or waits for the queue to be cancelled. -/
theorem cancelUnwaited_cases (s : FlowDriverState) (key : Key) :
    s.cancelUnwaited key = s
      ∨ (∃ creator, s.creators.lookup key = some creator ∧ s.attached = true
          ∧ s.cancelUnwaited key = { s with creators := s.creators.filter (·.1 != key), cancels := key :: s.cancels })
      ∨ (∃ creator, s.creators.lookup key = some creator ∧ s.attached = false
          ∧ s.cancelUnwaited key
            = { s with creators := s.creators.filter (·.1 != key), toCancel := s.toCancel ++ [key] }) := by
  unfold FlowDriverState.cancelUnwaited
  split
  · exact Or.inl rfl
  · rename_i creator found
    by_cases kept : ((s.callOf creator).map (·.state) != some FlowCallState.closed || s.isDone key) = true
    · exact Or.inl (by simp only [kept, ↓reduceIte])
    · by_cases waited : s.waitedFor key = true
      · exact Or.inl (by simp only [kept, waited, Bool.false_eq_true, ↓reduceIte])
      · have unwaited : s.waitedFor key = false := by simpa using waited
        simp only [kept, unwaited, Bool.false_eq_true, ↓reduceIte]
        rcases cancelTask_cases s key with ⟨attached, eq⟩ | ⟨attached, eq⟩
        · exact Or.inr (Or.inl ⟨creator, found, attached, eq⟩)
        · exact Or.inr (Or.inr ⟨creator, found, attached, eq⟩)

theorem KeysOnce.cancelUnwaited {s : FlowDriverState} (h : KeysOnce s) (key : Key) : KeysOnce (s.cancelUnwaited key) := by
  have queued : ∀ creator, s.creators.lookup key = some creator → key ∈ s.queuedKeys := fun creator found =>
    (open_queued h (h.creators _ (lookup_mem key creator s.creators found))).1
  rcases cancelUnwaited_cases s key with eq | ⟨creator, found, attached, eq⟩ | ⟨creator, found, attached, eq⟩ <;> rw [eq]
  · exact h
  · refine ⟨h.once, h.sent, h.attached, ?_, h.opened, h.waits,
      fun creator mem => h.creators creator (List.mem_filter.mp mem).1, ?_⟩
    · intro loose; rw [attached] at loose; cases loose
    · intro other mem
      simp only [List.cons_append, List.mem_cons] at mem
      exact mem.elim (fun same => same ▸ queued creator found) (h.cancels other)
  · refine ⟨h.once, h.sent, h.attached, h.unattached, h.opened, h.waits,
      fun creator mem => h.creators creator (List.mem_filter.mp mem).1, ?_⟩
    intro other mem
    rw [← List.append_assoc] at mem
    rcases List.mem_append.mp mem with old | new
    · exact h.cancels other old
    · simp only [List.mem_singleton] at new; exact new ▸ queued creator found

theorem KeysOnce.cancelEach {s : FlowDriverState} (h : KeysOnce s) (keys : List Key) :
    KeysOnce (keys.foldl FlowDriverState.cancelUnwaited s) := by
  induction keys generalizing s with
  | nil => exact h
  | cons key rest ih => exact ih (h.cancelUnwaited key)

theorem KeysOnce.endCall {s : FlowDriverState} (h : KeysOnce s) (call : FlowCallPath) (state : FlowCallState) :
    KeysOnce (s.endCall call state) := by
  unfold FlowDriverState.endCall
  split
  · exact h
  · rename_i found _
    by_cases over : (found.state != FlowCallState.running) = true
    · simp only [over, ↓reduceIte]; exact h
    · simp only [over, Bool.false_eq_true, ↓reduceIte]
      have base : KeysOnce { (s.setCall call fun c => { c with state := state }) with
          running := s.running - 1, emittedRows := closeRowsOf s.emittedRows call,
          arrivalsMade := closeArrivalsOf s.arrivalsMade call, asksMade := closeAsksOf s.asksMade call } :=
        h.congr rfl rfl rfl rfl rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)
      by_cases closed : (state == FlowCallState.closed) = true
      · simp only [closed, ↓reduceIte]; exact base.cancelEach _
      · simp only [closed, Bool.false_eq_true, ↓reduceIte]; exact base

theorem KeysOnce.ended {s : FlowDriverState} (h : KeysOnce s) (call : FlowCallPath) (how : TaskEnd) :
    KeysOnce (s.ended call how).1 := by
  unfold FlowDriverState.ended
  split
  · exact h
  · rename_i found _
    by_cases over : (found.state != FlowCallState.running) = true
    · simp only [over, ↓reduceIte]; exact h
    · simp only [over, Bool.false_eq_true, ↓reduceIte]; exact h.endCall _ _

theorem KeysOnce.attach {s : FlowDriverState} (h : KeysOnce s) : KeysOnce s.attach := by
  refine ⟨h.once, ?_, fun _ => rfl, ?_, h.opened, h.waits, h.creators, ?_⟩
  · show (s.outbox.reverse ++ s.sent).reverse ++ [] = s.queuedKeys
    rw [← h.sent]; simp
  · intro loose; cases loose
  · intro key mem
    refine h.cancels key ?_
    simp only [FlowDriverState.attach, List.append_nil, List.mem_append, List.mem_reverse] at mem
    exact List.mem_append.mpr mem.symm

theorem KeysOnce.closeStuck {s : FlowDriverState} (h : KeysOnce s) (ready : Bool) : KeysOnce (s.closeStuck ready).1 := by
  unfold FlowDriverState.closeStuck
  split
  · exact h
  · exact h.congr rfl rfl rfl rfl rfl rfl rfl rfl (fun _ mem => (List.mem_filter.mp mem).1) (fun _ mem => mem)

theorem KeysOnce.cancelRest {s : FlowDriverState} (h : KeysOnce s) : KeysOnce s.cancelRest :=
  h.congr rfl rfl rfl rfl rfl rfl rfl rfl (fun _ mem => by cases mem) (fun _ mem => mem)

theorem KeysOnce.closeEach {s : FlowDriverState} (h : KeysOnce s) (paths : List FlowCallPath) :
    KeysOnce (paths.foldl (fun s path => s.endCall path .closed) s) := by
  induction paths generalizing s with
  | nil => exact h
  | cons path rest ih => exact ih (h.endCall path .closed)

theorem KeysOnce.closeRest {s : FlowDriverState} (h : KeysOnce s) : KeysOnce s.closeRest :=
  h.closeEach _

theorem KeysOnce.endStuck {s : FlowDriverState} (h : KeysOnce s) (ready : Bool) : KeysOnce (s.endStuck ready) := by
  have cleared : KeysOnce { s with stuck := [] } :=
    h.congr rfl rfl rfl rfl rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)
  unfold FlowDriverState.endStuck
  split
  · exact cleared
  · exact cleared.closeEach _

/-! ## Emitted rows -/

theorem KeysOnce.emitted {s : FlowDriverState} (h : KeysOnce s) (key : Key) : KeysOnce (s.emitted key) := by
  unfold FlowDriverState.emitted
  split
  · exact h
  · exact h.congr rfl rfl rfl rfl rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)

theorem KeysOnce.iterate {s : FlowDriverState} (h : KeysOnce s) (call : FlowCallPath) (key : Key) :
    KeysOnce (s.iterate call key).1 := by
  have base := h.ownWaited (some call) key
  have made : KeysOnce
      { s.ownWaited (some call) key with
        emittedRows := (s.ownWaited (some call) key).emittedRows
          ++ [{ id := (s.ownWaited (some call) key).emittedIds, key := key, call := call }],
        emittedIds := (s.ownWaited (some call) key).emittedIds + 1 } :=
    base.congr rfl rfl rfl rfl rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)
  exact (made.before key).enqueue

/-- What `nextRow` does to the record: nothing, when no `EmittedRows` has the id or the flow
call that reads did not create it; else what `EmittedRows.next` does to that one. -/
theorem nextRow_cases (s : FlowDriverState) (call : FlowCallPath) (id : Nat) :
    (s.nextRow call id).1 = s
      ∨ (s.nextRow call id).1 =
        { s with emittedRows := s.emittedRows.map fun r =>
            if r.id == id then (r.next (s.rowsGiven r.key) (s.isDone r.key)).1 else r } := by
  unfold FlowDriverState.nextRow
  split
  · exact Or.inl rfl
  · split
    · exact Or.inl rfl
    · exact Or.inr rfl

theorem KeysOnce.nextRow {s : FlowDriverState} (h : KeysOnce s) (call : FlowCallPath) (id : Nat) :
    KeysOnce (s.nextRow call id).1 := by
  rcases nextRow_cases s call id with eq | eq <;> rw [eq]
  · exact h
  · exact h.congr rfl rfl rfl rfl rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)

/-- What `closeRows` does: nothing, when no `EmittedRows` of the id is open or an open `Arrivals`
reads it; else it closes that one, and cancels the task of its key when the task has a creator and
no flow call waits for it any more. -/
theorem closeRows_cases (s : FlowDriverState) (id : Nat) :
    s.closeRows id = s
      ∨ (∃ rows, s.emittedRows.find? (·.id == id) = some rows ∧ rows.state = .«open» ∧ s.readByOpen id = false
          ∧ s.closeRows id = s.closedRows id)
      ∨ (∃ rows, s.emittedRows.find? (·.id == id) = some rows ∧ rows.state = .«open» ∧ s.readByOpen id = false
          ∧ (s.creators.lookup rows.key).isSome = true ∧ (s.closedRows id).waitedFor rows.key = false
          ∧ s.closeRows id = (s.closedRows id).cancelTask rows.key) := by
  unfold FlowDriverState.closeRows
  split
  · exact Or.inl rfl
  · rename_i rows found
    by_cases shut : (rows.state != EmittedRowsState.«open» || s.readByOpen id) = true
    · exact Or.inl (by simp only [shut, ↓reduceIte])
    · have opened : rows.state = .«open» := by simp only [Bool.or_eq_true, not_or] at shut; simpa using shut.1
      have free : s.readByOpen id = false := by simp only [Bool.or_eq_true, not_or] at shut; simpa using shut.2
      simp only [shut, Bool.false_eq_true, ↓reduceIte]
      by_cases cancels : ((s.creators.lookup rows.key).isSome && !(s.closedRows id).waitedFor rows.key) = true
      · simp only [Bool.and_eq_true, Bool.not_eq_true'] at cancels
        refine Or.inr (Or.inr ⟨rows, found, opened, free, cancels.1, cancels.2, ?_⟩)
        simp [cancels.1, cancels.2]
      · refine Or.inr (Or.inl ⟨rows, found, opened, free, ?_⟩)
        simp only [Bool.and_eq_true, Bool.not_eq_true', not_and] at cancels
        cases has : (s.creators.lookup rows.key).isSome
        · simp
        · have waited : (s.closedRows id).waitedFor rows.key = true := by simpa using cancels has
          simp [waited]

theorem KeysOnce.cancelTask {s : FlowDriverState} (h : KeysOnce s) {key : Key} (queued : key ∈ s.queuedKeys) :
    KeysOnce (s.cancelTask key) := by
  rcases cancelTask_cases s key with ⟨attached, eq⟩ | ⟨attached, eq⟩ <;> rw [eq]
  · refine ⟨h.once, h.sent, h.attached, ?_, h.opened, h.waits,
      fun creator mem => h.creators creator (List.mem_filter.mp mem).1, ?_⟩
    · intro loose; rw [attached] at loose; cases loose
    · intro other mem
      simp only [List.cons_append, List.mem_cons] at mem
      exact mem.elim (fun same => same ▸ queued) (h.cancels other)
  · refine ⟨h.once, h.sent, h.attached, h.unattached, h.opened, h.waits,
      fun creator mem => h.creators creator (List.mem_filter.mp mem).1, ?_⟩
    intro other mem
    rw [← List.append_assoc] at mem
    rcases List.mem_append.mp mem with old | new
    · exact h.cancels other old
    · simp only [List.mem_singleton] at new; exact new ▸ queued

theorem KeysOnce.closeRows {s : FlowDriverState} (h : KeysOnce s) (id : Nat) : KeysOnce (s.closeRows id) := by
  have closed : KeysOnce (s.closedRows id) :=
    h.congr rfl rfl rfl rfl rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)
  rcases closeRows_cases s id with eq | ⟨_, _, _, _, eq⟩ | ⟨rows, _, _, _, creator, _, eq⟩ <;> rw [eq]
  · exact h
  · exact closed
  · obtain ⟨value, found⟩ := Option.isSome_iff_exists.mp creator
    exact closed.cancelTask (open_queued h (h.creators _ (lookup_mem rows.key value s.creators found))).1

/-! ## The calls of an `Arrivals` -/

/-- `t` is `s` but for its `Arrivals`, the rows it records of them, and its `EmittedRows`, each as
it was or as `EmittedRows.next` leaves it: what a read of an `Arrivals` changes. -/
def Advanced (s t : FlowDriverState) : Prop :=
  ∃ (made : List Arrivals) (records : List ArrivalRow) (f : EmittedRows → EmittedRows),
    (∀ rows, f rows = rows ∨ f rows = (rows.next (s.rowsGiven rows.key) (s.isDone rows.key)).1)
      ∧ t = { s with arrivalsMade := made, emittedRows := s.emittedRows.map f, arrivalRows := records }

theorem Advanced.refl (s : FlowDriverState) : Advanced s s := by
  refine ⟨s.arrivalsMade, s.arrivalRows, fun rows => rows, fun _ => Or.inl rfl, ?_⟩
  rw [List.map_id']

theorem setArrivals_advanced (s : FlowDriverState) (id : Nat) (change : Arrivals → Arrivals) :
    Advanced s (s.setArrivals id change) := by
  refine ⟨(s.setArrivals id change).arrivalsMade, s.arrivalRows, fun rows => rows, fun _ => Or.inl rfl, ?_⟩
  rw [List.map_id']
  rfl

theorem takeItem_advanced (s : FlowDriverState) (env : ArrivalsEnv) (a : Arrivals) (item : ArrivalItem) (follows : Bool) :
    Advanced s (s.takeItem env a item follows) := by
  refine ⟨_, _, _, fun rows => ?_, rfl⟩
  split
  · exact Or.inr rfl
  · exact Or.inl rfl

theorem endArrivals_advanced (s : FlowDriverState) (a : Arrivals) (follows : Bool) :
    Advanced s (s.endArrivals a follows) := by
  refine ⟨_, _, _, fun rows => ?_, rfl⟩
  split
  · exact Or.inr rfl
  · exact Or.inl rfl

theorem liveNext_advanced (s : FlowDriverState) (env : ArrivalsEnv) (a : Arrivals) (follows : Bool) :
    Advanced s (s.liveNext env a follows).1 := by
  unfold FlowDriverState.liveNext
  split
  · exact takeItem_advanced _ _ _ _ _
  · split
    · exact endArrivals_advanced _ _ _
    · exact setArrivals_advanced _ _ _

/-- A read of an `Arrivals` changes only the `Arrivals`, the rows recorded of them, and the
`EmittedRows` an `Arrivals` reads, each as `EmittedRows.next` changes one. -/
theorem nextArrival_advanced (s : FlowDriverState) (env : ArrivalsEnv) (call : FlowCallPath) (id : Nat) :
    Advanced s (s.nextArrival env call id).1 := by
  unfold FlowDriverState.nextArrival
  split
  · exact Advanced.refl s
  · split
    · exact Advanced.refl s
    · split
      · exact Advanced.refl s
      · split
        · exact liveNext_advanced _ _ _ _
        · split
          · exact liveNext_advanced _ _ _ _
          · split
            · exact takeItem_advanced _ _ _ _ _
            · split
              · exact liveNext_advanced _ _ _ _
              · exact setArrivals_advanced _ _ _

theorem KeysOnce.advanced {s t : FlowDriverState} (h : KeysOnce s) (step : Advanced s t) : KeysOnce t := by
  obtain ⟨_, _, _, _, rfl⟩ := step
  exact h.congr rfl rfl rfl rfl rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)

theorem KeysOnce.nextArrival {s : FlowDriverState} (h : KeysOnce s) (env : ArrivalsEnv) (call : FlowCallPath)
    (id : Nat) : KeysOnce (s.nextArrival env call id).1 :=
  h.advanced (nextArrival_advanced s env call id)

/-- What `addSource` does: nothing; or, of an open `Arrivals` that the source may join, the source
is added, and the task of a source of the task itself (`ofTask`) is counted among the own of the flow
call of the `Arrivals`, and queued. -/
theorem addSource_cases (s : FlowDriverState) (id : Nat) (source : ArrivalSource) :
    s.addSource id source = s
      ∨ ∃ a key, s.arrivalsOf id = some a ∧ s.sourceKey source = some key ∧ a.state = .«open»
          ∧ s.fits a source = true
          ∧ ((source.ofTask = true ∧ s.addSource id source
              = ((s.setArrivals id fun b => { b with sources := b.sources ++ [source], waiting := false }).ownWaited
                  (some a.call) key).enqueue key)
            ∨ (source.ofTask = false ∧ s.addSource id source
              = s.setArrivals id fun b => { b with sources := b.sources ++ [source], waiting := false })) := by
  unfold FlowDriverState.addSource
  split
  · rename_i a key found keyed
    by_cases ok : (a.state == .«open» && s.fits a source) = true
    · simp only [Bool.and_eq_true, beq_iff_eq] at ok
      refine Or.inr ⟨a, key, found, keyed, ok.1, ok.2, ?_⟩
      cases task : source.ofTask
      · exact .inr ⟨rfl, by simp [ok.1, ok.2]⟩
      · exact .inl ⟨rfl, by simp [ok.1, ok.2]⟩
    · exact Or.inl (by simp only [ok, Bool.false_eq_true, ↓reduceIte])
  · exact Or.inl rfl

theorem KeysOnce.setArrivals {s : FlowDriverState} (h : KeysOnce s) (id : Nat) (change : Arrivals → Arrivals) :
    KeysOnce (s.setArrivals id change) :=
  h.congr rfl rfl rfl rfl rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)

theorem KeysOnce.addSource {s : FlowDriverState} (h : KeysOnce s) (id : Nat) (source : ArrivalSource) :
    KeysOnce (s.addSource id source) := by
  rcases addSource_cases s id source with eq | ⟨a, key, _, _, _, _, ⟨_, eq⟩ | ⟨_, eq⟩⟩ <;> rw [eq]
  · exact h
  · exact (((h.setArrivals _ _).ownWaited _ key).before key).enqueue
  · exact h.setArrivals _ _

theorem KeysOnce.addEach {s : FlowDriverState} (h : KeysOnce s) (id : Nat) (sources : List ArrivalSource) :
    KeysOnce (sources.foldl (fun t source => t.addSource id source) s) := by
  induction sources generalizing s with
  | nil => exact h
  | cons source rest ih => exact ih (h.addSource id source)

/-- What `arrivals` does: nothing, outside any flow call; or a new `Arrivals` of the flow call, to
which each source is added in order. -/
theorem arrivals_cases (s : FlowDriverState) (call : FlowCallPath) (oracle : List ArrivalItem) (marks : List (Option ArrivalMark))
    (sources : List ArrivalSource) :
    ((s.arrivals call oracle marks sources).1 = s ∧ s.callOf call = none)
      ∨ ∃ found, s.callOf call = some found
          ∧ (s.arrivals call oracle marks sources).1
            = sources.foldl (fun t source => t.addSource s.arrivalsIds source) (s.openArrivals call oracle marks found.arrivals) := by
  unfold FlowDriverState.arrivals
  split
  · rename_i none
    exact Or.inl ⟨rfl, none⟩
  · rename_i found is
    exact Or.inr ⟨found, is, rfl⟩

theorem KeysOnce.arrivals {s : FlowDriverState} (h : KeysOnce s) (call : FlowCallPath) (oracle : List ArrivalItem) (marks : List (Option ArrivalMark))
    (sources : List ArrivalSource) : KeysOnce (s.arrivals call oracle marks sources).1 := by
  rcases arrivals_cases s call oracle marks sources with ⟨eq, _⟩ | ⟨found, _, eq⟩ <;> rw [eq]
  · exact h
  · refine KeysOnce.addEach ?_ _ _
    exact (h.setCall call fun c => { c with arrivals := c.arrivals + 1 }).congr (s' := s.openArrivals call oracle marks found.arrivals)
      rfl rfl rfl rfl rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)

/-- What `letGo` does: nothing, or the key has a creator, nothing waits for it, and it is
cancelled. -/
theorem letGo_cases (s : FlowDriverState) (key : Key) :
    s.letGo key = s
      ∨ ((s.creators.lookup key).isSome = true ∧ s.waitedFor key = false ∧ s.letGo key = s.cancelTask key) := by
  unfold FlowDriverState.letGo
  by_cases cancels : ((s.creators.lookup key).isSome && !s.waitedFor key) = true
  · simp only [Bool.and_eq_true, Bool.not_eq_true'] at cancels
    exact Or.inr ⟨cancels.1, cancels.2, by simp [cancels.1, cancels.2]⟩
  · exact Or.inl (by simp only [cancels, Bool.false_eq_true, ↓reduceIte])

theorem KeysOnce.letGo {s : FlowDriverState} (h : KeysOnce s) (key : Key) : KeysOnce (s.letGo key) := by
  rcases letGo_cases s key with eq | ⟨creator, _, eq⟩ <;> rw [eq]
  · exact h
  · obtain ⟨value, found⟩ := Option.isSome_iff_exists.mp creator
    exact h.cancelTask (open_queued h (h.creators _ (lookup_mem key value s.creators found))).1

theorem KeysOnce.letEach {s : FlowDriverState} (h : KeysOnce s) (keys : List Key) :
    KeysOnce (keys.foldl FlowDriverState.letGo s) := by
  induction keys generalizing s with
  | nil => exact h
  | cons key rest ih => exact ih (h.letGo key)

/-- What `closeArrivals` does: nothing, when no `Arrivals` of the id is open; else it closes that
one and the `EmittedRows` it reads, then lets go of the task of each source it still waited on. -/
theorem closeArrivals_cases (s : FlowDriverState) (id : Nat) :
    s.closeArrivals id = s
      ∨ ∃ a, s.arrivalsOf id = some a ∧ a.state = .«open»
          ∧ s.closeArrivals id = (a.sources.filterMap (s.pendingKey a)).foldl FlowDriverState.letGo (s.closedArrivals a) := by
  unfold FlowDriverState.closeArrivals
  split
  · exact Or.inl rfl
  · rename_i a found
    by_cases shut : (a.state != ArrivalsState.«open») = true
    · exact Or.inl (by simp only [shut, ↓reduceIte])
    · have opened : a.state = .«open» := by simpa using shut
      exact Or.inr ⟨a, found, opened, by simp only [shut, Bool.false_eq_true, ↓reduceIte]⟩

theorem KeysOnce.closeArrivals {s : FlowDriverState} (h : KeysOnce s) (id : Nat) : KeysOnce (s.closeArrivals id) := by
  rcases closeArrivals_cases s id with eq | ⟨a, _, _, eq⟩ <;> rw [eq]
  · exact h
  · exact KeysOnce.letEach (s := s.closedArrivals a)
      (h.congr rfl rfl rfl rfl rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)) _

theorem KeysOnce.started {s : FlowDriverState} (h : KeysOnce s) (key : Key) : KeysOnce (s.started key) :=
  h.congr rfl rfl rfl rfl rfl rfl rfl rfl (fun _ mem => mem) (fun _ mem => mem)

/-- A call about the questions changes nothing the keys read. -/
theorem KeysOnce.asksOnly {s t : FlowDriverState} (h : KeysOnce s) (only : AsksOnly s t) : KeysOnce t := by
  rw [only]; exact { h with }

/-- A wait for an outcome changes nothing the keys read; nor does the run's word that it knows
outcomes (`KeysOnce.decidedOnly`). -/
theorem KeysOnce.outcomesOnly {s t : FlowDriverState} (h : KeysOnce s) (only : OutcomesOnly s t) : KeysOnce t := by
  rw [only]; exact { h with }

theorem KeysOnce.decidedOnly {s t : FlowDriverState} (h : KeysOnce s) (only : DecidedOnly s t) : KeysOnce t := by
  rw [only]; exact { h with }

/-- Nor does a question given as an item, nor a deadline flow code makes. -/
theorem KeysOnce.askedOnly {s t : FlowDriverState} (h : KeysOnce s) (only : AskedOnly s t) : KeysOnce t := by
  rw [only]; exact { h with }

theorem KeysOnce.deadlineOnly {s t : FlowDriverState} (h : KeysOnce s) (only : DeadlineOnly s t) : KeysOnce t := by
  rw [only.1]; exact { h with }

/-! ## Every record the driver reaches -/

theorem Reachable.keys {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) : KeysOnce s := by
  induction h with
  | start =>
    refine ⟨List.nodup_nil, rfl, fun _ => rfl, fun _ => rfl, rfl, ?_, ?_, ?_⟩ <;> intro _ mem <;> cases mem
  | createTop _ ih => exact ih.create none
  | create up _ _ ih => exact ih.create (some up)
  | add call key cancellable _ ih => exact ih.add call key cancellable
  | wait call key _ ih => exact ih.wait call key
  | waited call stop past _ ih => exact ih.waited call stop past
  | followUp result _ ih => exact ih.followUp replay result
  | give _ ih => exact ih.give
  | cancelled call _ ih => exact ih.cancelled call
  | ended call how _ ih => exact ih.ended call how
  | attach _ ih => exact ih.attach
  | closeStuck ready _ ih => exact ih.closeStuck ready
  | endStuck ready _ ih => exact ih.endStuck ready
  | cancelRest _ ih => exact ih.cancelRest
  | closeRest _ ih => exact ih.closeRest
  | emitted key _ ih => exact ih.emitted key
  | iterate call key _ ih => exact ih.iterate call key
  | nextRow call id _ ih => exact ih.nextRow call id
  | closeRows id _ ih => exact ih.closeRows id
  | arrivals call oracle marks sources _ ih => exact ih.arrivals call oracle marks sources
  | addSource id source _ ih => exact ih.addSource id source
  | nextArrival env call id _ ih => exact ih.nextArrival env call id
  | closeArrivals id _ ih => exact ih.closeArrivals id
  | started key _ ih => exact ih.started key
  | asked key _ ih => exact ih.askedOnly (asked_only _ key)
  | iterateAsks call key _ ih => exact ih.asksOnly (iterateAsks_only _ call key)
  | nextAsk call id _ ih => exact ih.asksOnly (nextAsk_only _ call id)
  | closeAsks id _ ih => exact ih.asksOnly (closeAsks_only _ id)
  | answer key number _ ih => exact ih.asksOnly (answer_only _ key number)
  | awaitOutcome call handle key known _ ih => exact ih.outcomesOnly (awaitOutcome_only _ call handle key known)
  | decided handles known _ ih => exact ih.decidedOnly (decided_only _ handles known)
  | deadline call time fresh _ ih => exact ih.deadlineOnly (deadline_only _ call time fresh)
  | tick now _ ih => exact ih.decidedOnly (due_only _ _ _)
  | dueRecorded _ ih => exact ih.decidedOnly (due_only _ _ _)

/-- The queue is given each key once: what it was given holds no key twice, in whatever
order flow code created its tasks and waited for them. -/
theorem Reachable.sent_once {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s) :
    s.sent.Nodup := by
  have keys := h.keys
  have once := keys.once
  rw [← keys.sent, List.nodup_append] at once
  exact (List.pairwise_reverse.mp once.1).imp fun differ same => differ same.symm

/-- Once the queue is attached, it was given every key the driver queued, in the order the
driver queued them. -/
theorem Reachable.sent_all {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s)
    (attached : s.attached = true) : s.sent.reverse = s.queuedKeys := by
  have keys := h.keys
  have sent := keys.sent
  rw [keys.attached attached, List.append_nil] at sent
  exact sent

/-- A key the driver cancels on the queue is one it gave the queue. -/
theorem Reachable.cancels_sent {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s)
    (key : Key) (cancelled : key ∈ s.cancels) : key ∈ s.sent := by
  have keys := h.keys
  by_cases attached : s.attached = true
  · have queued := keys.cancels key (List.mem_append_left _ cancelled)
    rw [← h.sent_all attached] at queued
    exact List.mem_reverse.mp queued
  · rw [keys.unattached (by simpa using attached)] at cancelled
    cases cancelled

/-- When `closeStuck` closes, a flow call runs and nothing may answer one: no callback is
ready, no result or row is kept, no key is open, and no open `Arrivals` waits for a deadline. -/
theorem closeStuck_quiet {s : FlowDriverState} {ready : Bool} (closes : (s.closeStuck ready).2 = true) :
    s.running ≠ 0 ∧ ready = false ∧ s.results = [] ∧ s.replayed = [] ∧ s.«open» = [] ∧ s.emittedKept = []
      ∧ s.deadlinePending = false := by
  unfold FlowDriverState.closeStuck FlowDriverState.answerable at closes
  by_cases quiet : (s.running == 0 || (ready || !s.results.isEmpty || !s.replayed.isEmpty || !s.«open».isEmpty
      || !s.emittedKept.isEmpty) || s.deadlinePending) = true
  · simp [quiet] at closes
  · simp only [Bool.or_eq_true, not_or, Bool.not_eq_true', Bool.not_eq_false, List.isEmpty_iff, beq_iff_eq,
      Bool.not_eq_true] at quiet
    obtain ⟨⟨running, ⟨⟨⟨⟨unready, results⟩, replayed⟩, opened⟩, kept⟩⟩, deadline⟩ := quiet
    exact ⟨running, unready, results, replayed, opened, kept, deadline⟩

/-- When the driver closes the flow calls that nothing will answer, no flow call waits for
a task, and every task the driver queued has given its result. -/
theorem Reachable.stuck_waits_for_no_task {replay : List (Key × Nat)} {s : FlowDriverState}
    (h : Reachable replay s) (ready : Bool) (closes : (s.closeStuck ready).2 = true) :
    s.waiters = [] ∧ ∀ key ∈ s.queuedKeys, s.isDone key = true := by
  have keys := h.keys
  have none_open : s.«open» = [] := (closeStuck_quiet closes).2.2.2.2.1
  refine ⟨?_, ?_⟩
  · cases waiters : s.waiters with
    | nil => rfl
    | cons waiter rest =>
      have mem := keys.waits waiter (by rw [waiters]; exact List.mem_cons_self)
      rw [none_open] at mem
      cases mem
  · intro key queued
    have empty := keys.opened
    rw [none_open] at empty
    have none := List.filter_eq_nil_iff.mp empty.symm key queued
    simpa using none

/-! ## What the driver gives the queue only grows -/

/-- `t` gave the queue every task and every cancel that `s` gave it, in the same order, with
any new ones after them (at the head of `sent` and `cancels`), and stays attached once `s` is. -/
structure Grows (s t : FlowDriverState) : Prop where
  sent : s.sent <:+ t.sent
  cancels : s.cancels <:+ t.cancels
  attached : s.attached = true → t.attached = true

theorem Grows.refl (s : FlowDriverState) : Grows s s :=
  ⟨List.suffix_refl _, List.suffix_refl _, id⟩

theorem Grows.trans {s t u : FlowDriverState} (first : Grows s t) (second : Grows t u) : Grows s u :=
  ⟨first.sent.trans second.sent, first.cancels.trans second.cancels, second.attached ∘ first.attached⟩

/-- A record that gave the queue what `s` gave it, and is attached as `s` is. -/
theorem Grows.same {s t : FlowDriverState} (sent : t.sent = s.sent) (cancels : t.cancels = s.cancels)
    (attached : t.attached = s.attached) : Grows s t :=
  ⟨by rw [sent]; exact List.suffix_refl _, by rw [cancels]; exact List.suffix_refl _, by rw [attached]; exact id⟩

theorem enqueue_grows (s : FlowDriverState) (key : Key) : Grows s (s.enqueue key) := by
  rcases enqueue_cases s key with ⟨eq, _⟩ | ⟨_, _, _, eq⟩ | ⟨_, _, _, eq⟩ <;> rw [eq]
  · exact Grows.refl s
  · exact ⟨List.suffix_cons _ _, List.suffix_refl _, id⟩
  · exact Grows.same rfl rfl rfl

theorem setCall_grows (s : FlowDriverState) (path : FlowCallPath) (change : FlowCall → FlowCall) :
    Grows s (s.setCall path change) :=
  Grows.same rfl rfl rfl

theorem create_grows (s : FlowDriverState) (parent : Option FlowCallPath) : Grows s (s.create parent).1 := by
  cases parent <;> exact Grows.same rfl rfl rfl

theorem add_grows (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) (cancellable : Bool) :
    Grows s (s.add call key cancellable) := by
  have created : Grows s (s.created call key cancellable) := by
    unfold FlowDriverState.created
    cases call with
    | none => exact Grows.refl s
    | some path =>
      dsimp only
      split
      · exact Grows.same rfl rfl rfl
      · exact Grows.refl s
  exact created.trans (enqueue_grows _ key)

theorem ownWaited_grows (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) :
    Grows s (s.ownWaited call key) := by
  unfold FlowDriverState.ownWaited
  cases call with
  | none => exact Grows.refl s
  | some path =>
    dsimp only
    split
    · exact Grows.same rfl rfl rfl
    · exact Grows.refl s

theorem wait_grows (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) : Grows s (s.wait call key).1 := by
  unfold FlowDriverState.wait
  have owned := ownWaited_grows s call key
  split
  · exact owned
  · have waits : Grows (s.ownWaited call key) ((s.ownWaited call key).waiting call key) := by
      unfold FlowDriverState.waiting
      cases call <;> exact Grows.same rfl rfl rfl
    exact owned.trans (waits.trans (enqueue_grows _ key))

theorem waited_grows (s : FlowDriverState) (call : Option FlowCallPath) (stop : Stop) (past : Bool) :
    Grows s (s.waited call stop past).1 := by
  unfold FlowDriverState.waited
  cases call with
  | none => exact Grows.refl s
  | some path =>
    dsimp only
    split
    · exact Grows.same rfl rfl rfl
    · exact Grows.refl s

theorem followUp_grows (replay : List (Key × Nat)) (s : FlowDriverState) (result : FlowResult) :
    Grows s (followUp replay s result) := by
  unfold FlowDriverState.followUp
  split <;> exact Grows.same rfl rfl rfl

theorem give_grows (s : FlowDriverState) : Grows s s.give.1 := by
  have taken : Grows s s.takeNext := by
    unfold FlowDriverState.takeNext
    split <;> exact Grows.same rfl rfl rfl
  have got : ∀ (t : FlowDriverState) (result : FlowResult), Grows t (t.got result) := fun t result => by
    unfold FlowDriverState.got
    split <;> exact Grows.same rfl rfl rfl
  rcases give_cases s with ⟨key, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨result, _, _, _, _, eq⟩ | ⟨result, _, _, _, eq⟩
    <;> rw [eq]
  · exact Grows.same rfl rfl rfl
  · exact Grows.refl s
  · exact Grows.same rfl rfl rfl
  · exact taken.trans (got _ result)

theorem cancelled_grows (s : FlowDriverState) (call : FlowCallPath) : Grows s (s.cancelled call) :=
  Grows.same rfl rfl rfl

theorem cancelTask_grows (s : FlowDriverState) (key : Key) : Grows s (s.cancelTask key) := by
  rcases cancelTask_cases s key with ⟨_, eq⟩ | ⟨_, eq⟩ <;> rw [eq]
  · exact ⟨List.suffix_refl _, List.suffix_cons _ _, id⟩
  · exact Grows.same rfl rfl rfl

theorem cancelUnwaited_grows (s : FlowDriverState) (key : Key) : Grows s (s.cancelUnwaited key) := by
  rcases cancelUnwaited_cases s key with eq | ⟨_, _, _, eq⟩ | ⟨_, _, _, eq⟩ <;> rw [eq]
  · exact Grows.refl s
  · exact ⟨List.suffix_refl _, List.suffix_cons _ _, id⟩
  · exact Grows.same rfl rfl rfl

theorem cancelEach_grows (s : FlowDriverState) (keys : List Key) :
    Grows s (keys.foldl FlowDriverState.cancelUnwaited s) := by
  induction keys generalizing s with
  | nil => exact Grows.refl s
  | cons key rest ih => exact (cancelUnwaited_grows s key).trans (ih _)

theorem endCall_grows (s : FlowDriverState) (call : FlowCallPath) (state : FlowCallState) :
    Grows s (s.endCall call state) := by
  unfold FlowDriverState.endCall
  split
  · exact Grows.refl s
  · rename_i found _
    by_cases over : (found.state != FlowCallState.running) = true
    · simp only [over, ↓reduceIte]; exact Grows.refl s
    · simp only [over, Bool.false_eq_true, ↓reduceIte]
      have base : Grows s { (s.setCall call fun c => { c with state := state }) with
          running := s.running - 1, emittedRows := closeRowsOf s.emittedRows call,
          arrivalsMade := closeArrivalsOf s.arrivalsMade call, asksMade := closeAsksOf s.asksMade call } := Grows.same rfl rfl rfl
      by_cases closed : (state == FlowCallState.closed) = true
      · simp only [closed, ↓reduceIte]; exact base.trans (cancelEach_grows _ _)
      · simp only [closed, Bool.false_eq_true, ↓reduceIte]; exact base

theorem ended_grows (s : FlowDriverState) (call : FlowCallPath) (how : TaskEnd) : Grows s (s.ended call how).1 := by
  unfold FlowDriverState.ended
  split
  · exact Grows.refl s
  · split
    · exact Grows.refl s
    · exact endCall_grows _ _ _

theorem attach_grows (s : FlowDriverState) : Grows s s.attach :=
  ⟨List.suffix_append _ _, List.suffix_append _ _, fun _ => rfl⟩

theorem closeStuck_grows (s : FlowDriverState) (ready : Bool) : Grows s (s.closeStuck ready).1 := by
  unfold FlowDriverState.closeStuck
  split
  · exact Grows.refl s
  · exact Grows.same rfl rfl rfl

theorem closeEach_grows (s : FlowDriverState) (paths : List FlowCallPath) :
    Grows s (paths.foldl (fun s path => s.endCall path .closed) s) := by
  induction paths generalizing s with
  | nil => exact Grows.refl s
  | cons path rest ih => exact (endCall_grows s path .closed).trans (ih _)

theorem endStuck_grows (s : FlowDriverState) (ready : Bool) : Grows s (s.endStuck ready) := by
  have cleared : Grows s { s with stuck := [] } := Grows.same rfl rfl rfl
  unfold FlowDriverState.endStuck
  split
  · exact cleared
  · exact cleared.trans (closeEach_grows _ _)

theorem emitted_grows (s : FlowDriverState) (key : Key) : Grows s (s.emitted key) := by
  unfold FlowDriverState.emitted
  split
  · exact Grows.refl s
  · exact Grows.same rfl rfl rfl

theorem iterate_grows (s : FlowDriverState) (call : FlowCallPath) (key : Key) : Grows s (s.iterate call key).1 := by
  have made : Grows (s.ownWaited (some call) key)
      { s.ownWaited (some call) key with
        emittedRows := (s.ownWaited (some call) key).emittedRows
          ++ [{ id := (s.ownWaited (some call) key).emittedIds, key := key, call := call }],
        emittedIds := (s.ownWaited (some call) key).emittedIds + 1 } := Grows.same rfl rfl rfl
  exact (ownWaited_grows s (some call) key).trans (made.trans (enqueue_grows _ key))

theorem nextRow_grows (s : FlowDriverState) (call : FlowCallPath) (id : Nat) : Grows s (s.nextRow call id).1 := by
  rcases nextRow_cases s call id with eq | eq <;> rw [eq]
  · exact Grows.refl s
  · exact Grows.same rfl rfl rfl

theorem closeRows_grows (s : FlowDriverState) (id : Nat) : Grows s (s.closeRows id) := by
  have closed : Grows s (s.closedRows id) := Grows.same rfl rfl rfl
  rcases closeRows_cases s id with eq | ⟨_, _, _, _, eq⟩ | ⟨rows, _, _, _, _, _, eq⟩ <;> rw [eq]
  · exact Grows.refl s
  · exact closed
  · exact closed.trans (cancelTask_grows _ _)

/-! ## Which functions give the queue a key -/

theorem cancelTask_sent (s : FlowDriverState) (key : Key) : (s.cancelTask key).sent = s.sent := by
  rcases cancelTask_cases s key with ⟨_, eq⟩ | ⟨_, eq⟩ <;> rw [eq]

theorem cancelUnwaited_sent (s : FlowDriverState) (key : Key) : (s.cancelUnwaited key).sent = s.sent := by
  rcases cancelUnwaited_cases s key with eq | ⟨_, _, _, eq⟩ | ⟨_, _, _, eq⟩ <;> rw [eq]

theorem cancelEach_sent (keys : List Key) :
    ∀ (s : FlowDriverState), (keys.foldl FlowDriverState.cancelUnwaited s).sent = s.sent := by
  induction keys with
  | nil => intro s; rfl
  | cons key rest ih => intro s; exact (ih _).trans (cancelUnwaited_sent s key)

theorem endCall_sent (s : FlowDriverState) (call : FlowCallPath) (state : FlowCallState) :
    (s.endCall call state).sent = s.sent := by
  unfold FlowDriverState.endCall
  split
  · rfl
  · split
    · rfl
    · dsimp only
      split
      · exact cancelEach_sent _ _
      · rfl

theorem closeEach_sent (paths : List FlowCallPath) :
    ∀ (s : FlowDriverState), (paths.foldl (fun s path => s.endCall path .closed) s).sent = s.sent := by
  induction paths with
  | nil => intro s; rfl
  | cons path rest ih => intro s; exact (ih _).trans (endCall_sent s path .closed)

theorem create_sent (s : FlowDriverState) (parent : Option FlowCallPath) : (s.create parent).1.sent = s.sent := by
  cases parent <;> rfl

theorem waited_sent (s : FlowDriverState) (call : Option FlowCallPath) (stop : Stop) (past : Bool) :
    (s.waited call stop past).1.sent = s.sent := by
  unfold FlowDriverState.waited
  cases call with
  | none => rfl
  | some path => dsimp only; split <;> rfl

theorem give_sent (s : FlowDriverState) : s.give.1.sent = s.sent := by
  have taken : s.takeNext.sent = s.sent := by
    unfold FlowDriverState.takeNext
    split <;> rfl
  have got : ∀ result, (s.takeNext.got result).sent = s.takeNext.sent := fun result => by
    unfold FlowDriverState.got
    split <;> rfl
  rcases give_cases s with ⟨key, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨result, _, _, _, _, eq⟩ | ⟨result, _, _, _, eq⟩
    <;> rw [eq] <;> first | rfl | exact (got _).trans taken

theorem ended_sent (s : FlowDriverState) (call : FlowCallPath) (how : TaskEnd) : (s.ended call how).1.sent = s.sent := by
  unfold FlowDriverState.ended
  split
  · rfl
  · split
    · rfl
    · exact endCall_sent _ _ _

theorem closeStuck_sent (s : FlowDriverState) (ready : Bool) : (s.closeStuck ready).1.sent = s.sent := by
  unfold FlowDriverState.closeStuck
  split <;> rfl

theorem endStuck_sent (s : FlowDriverState) (ready : Bool) : (s.endStuck ready).sent = s.sent := by
  unfold FlowDriverState.endStuck
  split
  · rfl
  · exact closeEach_sent _ _

theorem nextRow_sent (s : FlowDriverState) (call : FlowCallPath) (id : Nat) : (s.nextRow call id).1.sent = s.sent := by
  rcases nextRow_cases s call id with eq | eq <;> rw [eq] <;> rfl

theorem closeRows_sent (s : FlowDriverState) (id : Nat) : (s.closeRows id).sent = s.sent := by
  rcases closeRows_cases s id with eq | ⟨_, _, _, _, eq⟩ | ⟨rows, _, _, _, _, _, eq⟩ <;> rw [eq]
  · rfl
  · rw [cancelTask_sent]; rfl

theorem ownWaited_keys (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) :
    (s.ownWaited call key).queuedKeys = s.queuedKeys ∧ (s.ownWaited call key).sent = s.sent := by
  unfold FlowDriverState.ownWaited
  cases call with
  | none => exact ⟨rfl, rfl⟩
  | some path => dsimp only; split <;> exact ⟨rfl, rfl⟩

theorem enqueue_queued (s : FlowDriverState) {key : Key} (queued : key ∈ s.queuedKeys) : s.enqueue key = s := by
  rcases enqueue_cases s key with ⟨eq, _⟩ | ⟨fresh, _⟩ | ⟨fresh, _⟩
  · exact eq
  · exact absurd queued fresh
  · exact absurd queued fresh

/-- A wait for a key the driver queued gives the queue nothing. -/
theorem wait_sent (s : FlowDriverState) (call : Option FlowCallPath) {key : Key} (queued : key ∈ s.queuedKeys) :
    (s.wait call key).1.sent = s.sent := by
  obtain ⟨keys, sent⟩ := ownWaited_keys s call key
  unfold FlowDriverState.wait
  split
  · exact sent
  · have waits : ((s.ownWaited call key).waiting call key).queuedKeys = s.queuedKeys
        ∧ ((s.ownWaited call key).waiting call key).sent = s.sent := by
      unfold FlowDriverState.waiting
      cases call <;> exact ⟨keys, sent⟩
    show (FlowDriverState.enqueue _ key).sent = s.sent
    rw [enqueue_queued _ (by rw [waits.1]; exact queued)]
    exact waits.2

/-- Reading the rows of a key the driver queued gives the queue nothing. -/
theorem iterate_sent (s : FlowDriverState) (call : FlowCallPath) {key : Key} (queued : key ∈ s.queuedKeys) :
    (s.iterate call key).1.sent = s.sent := by
  obtain ⟨keys, sent⟩ := ownWaited_keys s (some call) key
  show (FlowDriverState.enqueue _ key).sent = s.sent
  rw [enqueue_queued _ (by exact keys ▸ queued)]
  exact sent

/-- What `add` gives the queue: nothing, for a key that was queued or whose result was given,
or the key. -/
theorem add_sent (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) (cancellable : Bool)
    (attached : s.attached = true) :
    ((s.add call key cancellable).sent = s.sent ∧ (key ∈ s.queuedKeys ∨ s.isDone key = true))
      ∨ (s.add call key cancellable).sent = key :: s.sent := by
  have same : (s.created call key cancellable).queuedKeys = s.queuedKeys ∧ (s.created call key cancellable).sent = s.sent
      ∧ (s.created call key cancellable).attached = s.attached ∧ (s.created call key cancellable).done = s.done := by
    unfold FlowDriverState.created
    cases call with
    | none => exact ⟨rfl, rfl, rfl, rfl⟩
    | some path => dsimp only; split <;> exact ⟨rfl, rfl, rfl, rfl⟩
  obtain ⟨keys, sent, still, done⟩ := same
  have isDone : (s.created call key cancellable).isDone key = s.isDone key := by
    simp [FlowDriverState.isDone, done]
  unfold FlowDriverState.add
  rcases enqueue_cases (s.created call key cancellable) key with ⟨eq, known⟩ | ⟨_, _, _, eq⟩ | ⟨_, _, loose, _⟩
  · left
    rw [eq, sent]
    rw [keys, isDone] at known
    exact ⟨rfl, known⟩
  · right
    rw [eq]
    show key :: (s.created call key cancellable).sent = key :: s.sent
    rw [sent]
  · rw [still, attached] at loose
    cases loose

theorem followUp_sent (replay : List (Key × Nat)) (s : FlowDriverState) (result : FlowResult) :
    (followUp replay s result).sent = s.sent
      ∧ (followUp replay s result).attached = s.attached := by
  unfold FlowDriverState.followUp
  split <;> exact ⟨rfl, rfl⟩

/-! ## Which functions queue a key

Before the queue is attached, the keys the driver queued wait in its outbox, not in `sent`; so what
a function gives the queue is told by the keys it queued (`queuedKeys`). Only `add`, and `wait`,
`iterate` and the sources of an `Arrivals` of a key not queued yet, queue a key; every other
function leaves the keys queued as they were. -/

theorem cancelTask_queuedKeys (s : FlowDriverState) (key : Key) : (s.cancelTask key).queuedKeys = s.queuedKeys := by
  rcases cancelTask_cases s key with ⟨_, eq⟩ | ⟨_, eq⟩ <;> rw [eq]

theorem cancelUnwaited_queuedKeys (s : FlowDriverState) (key : Key) :
    (s.cancelUnwaited key).queuedKeys = s.queuedKeys := by
  rcases cancelUnwaited_cases s key with eq | ⟨_, _, _, eq⟩ | ⟨_, _, _, eq⟩ <;> rw [eq]

theorem cancelEach_queuedKeys (keys : List Key) :
    ∀ (s : FlowDriverState), (keys.foldl FlowDriverState.cancelUnwaited s).queuedKeys = s.queuedKeys := by
  induction keys with
  | nil => intro s; rfl
  | cons key rest ih => intro s; exact (ih _).trans (cancelUnwaited_queuedKeys s key)

theorem endCall_queuedKeys (s : FlowDriverState) (call : FlowCallPath) (state : FlowCallState) :
    (s.endCall call state).queuedKeys = s.queuedKeys := by
  unfold FlowDriverState.endCall
  split
  · rfl
  · split
    · rfl
    · dsimp only
      split
      · exact cancelEach_queuedKeys _ _
      · rfl

theorem closeEach_queuedKeys (paths : List FlowCallPath) :
    ∀ (s : FlowDriverState), (paths.foldl (fun s path => s.endCall path .closed) s).queuedKeys = s.queuedKeys := by
  induction paths with
  | nil => intro s; rfl
  | cons path rest ih => intro s; exact (ih _).trans (endCall_queuedKeys s path .closed)

theorem create_queuedKeys (s : FlowDriverState) (parent : Option FlowCallPath) :
    (s.create parent).1.queuedKeys = s.queuedKeys := by
  cases parent <;> rfl

theorem waited_queuedKeys (s : FlowDriverState) (call : Option FlowCallPath) (stop : Stop) (past : Bool) :
    (s.waited call stop past).1.queuedKeys = s.queuedKeys := by
  unfold FlowDriverState.waited
  cases call with
  | none => rfl
  | some path => dsimp only; split <;> rfl

theorem give_queuedKeys (s : FlowDriverState) : s.give.1.queuedKeys = s.queuedKeys := by
  have taken : s.takeNext.queuedKeys = s.queuedKeys := by
    unfold FlowDriverState.takeNext
    split <;> rfl
  have got : ∀ result, (s.takeNext.got result).queuedKeys = s.takeNext.queuedKeys := fun result => by
    unfold FlowDriverState.got
    split <;> rfl
  rcases give_cases s with ⟨key, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨result, _, _, _, _, eq⟩ | ⟨result, _, _, _, eq⟩
    <;> rw [eq] <;> first | rfl | exact (got _).trans taken

theorem ended_queuedKeys (s : FlowDriverState) (call : FlowCallPath) (how : TaskEnd) :
    (s.ended call how).1.queuedKeys = s.queuedKeys := by
  unfold FlowDriverState.ended
  split
  · rfl
  · split
    · rfl
    · exact endCall_queuedKeys _ _ _

theorem closeStuck_queuedKeys (s : FlowDriverState) (ready : Bool) : (s.closeStuck ready).1.queuedKeys = s.queuedKeys := by
  unfold FlowDriverState.closeStuck
  split <;> rfl

theorem endStuck_queuedKeys (s : FlowDriverState) (ready : Bool) : (s.endStuck ready).queuedKeys = s.queuedKeys := by
  unfold FlowDriverState.endStuck
  split
  · rfl
  · exact closeEach_queuedKeys _ _

theorem nextRow_queuedKeys (s : FlowDriverState) (call : FlowCallPath) (id : Nat) :
    (s.nextRow call id).1.queuedKeys = s.queuedKeys := by
  rcases nextRow_cases s call id with eq | eq <;> rw [eq] <;> rfl

theorem closeRows_queuedKeys (s : FlowDriverState) (id : Nat) : (s.closeRows id).queuedKeys = s.queuedKeys := by
  rcases closeRows_cases s id with eq | ⟨_, _, _, _, eq⟩ | ⟨rows, _, _, _, _, _, eq⟩ <;> rw [eq]
  · rfl
  · rw [cancelTask_queuedKeys]; rfl

theorem wait_queuedKeys (s : FlowDriverState) (call : Option FlowCallPath) {key : Key} (queued : key ∈ s.queuedKeys) :
    (s.wait call key).1.queuedKeys = s.queuedKeys := by
  obtain ⟨keys, _⟩ := ownWaited_keys s call key
  unfold FlowDriverState.wait
  split
  · exact keys
  · have waits : ((s.ownWaited call key).waiting call key).queuedKeys = s.queuedKeys := by
      unfold FlowDriverState.waiting
      cases call <;> exact keys
    show (FlowDriverState.enqueue _ key).queuedKeys = s.queuedKeys
    rw [enqueue_queued _ (by rw [waits]; exact queued)]
    exact waits

theorem iterate_queuedKeys (s : FlowDriverState) (call : FlowCallPath) {key : Key} (queued : key ∈ s.queuedKeys) :
    (s.iterate call key).1.queuedKeys = s.queuedKeys := by
  obtain ⟨keys, _⟩ := ownWaited_keys s (some call) key
  show (FlowDriverState.enqueue _ key).queuedKeys = s.queuedKeys
  rw [enqueue_queued _ (by exact keys ▸ queued)]
  exact keys

/-- `add` queues the key, or the key was queued or its result given. -/
theorem add_queuedKeys (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) (cancellable : Bool) :
    ((s.add call key cancellable).queuedKeys = s.queuedKeys ∧ (key ∈ s.queuedKeys ∨ s.isDone key = true))
      ∨ (s.add call key cancellable).queuedKeys = s.queuedKeys ++ [key] := by
  have same : (s.created call key cancellable).queuedKeys = s.queuedKeys
      ∧ (s.created call key cancellable).done = s.done := by
    unfold FlowDriverState.created
    cases call with
    | none => exact ⟨rfl, rfl⟩
    | some path => dsimp only; split <;> exact ⟨rfl, rfl⟩
  unfold FlowDriverState.add
  rcases enqueue_cases (s.created call key cancellable) key with ⟨eq, known⟩ | ⟨fresh, _, _, eq⟩ | ⟨fresh, _, _, eq⟩
  · rw [eq, same.1]
    refine .inl ⟨rfl, ?_⟩
    rcases known with queued | done
    · exact .inl (same.1 ▸ queued)
    · refine .inr ?_
      simpa [FlowDriverState.isDone, same.2] using done
  · rw [eq, same.1]; exact .inr rfl
  · rw [eq, same.1]; exact .inr rfl

/-- `add` leaves the queue unattached, and gives it no key then. -/
theorem add_unattached (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) (cancellable : Bool)
    (loose : s.attached = false) :
    (s.add call key cancellable).attached = false ∧ (s.add call key cancellable).sent = s.sent := by
  have same : (s.created call key cancellable).attached = s.attached
      ∧ (s.created call key cancellable).sent = s.sent := by
    unfold FlowDriverState.created
    cases call with
    | none => exact ⟨rfl, rfl⟩
    | some path => dsimp only; split <;> exact ⟨rfl, rfl⟩
  unfold FlowDriverState.add
  rcases enqueue_cases (s.created call key cancellable) key with ⟨eq, _⟩ | ⟨_, _, yes, eq⟩ | ⟨_, _, _, eq⟩
  · rw [eq, same.1, same.2]; exact ⟨loose, rfl⟩
  · rw [same.1, loose] at yes; cases yes
  · rw [eq, same.1, same.2]; exact ⟨loose, rfl⟩

theorem followUp_queuedKeys (replay : List (Key × Nat)) (s : FlowDriverState) (result : FlowResult) :
    (followUp replay s result).queuedKeys = s.queuedKeys := by
  unfold FlowDriverState.followUp
  split <;> rfl

end FlowDriverState

/-- info: 'Contraagent.FlowDriverState.Reachable.sent_once' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.sent_once

/-- info: 'Contraagent.FlowDriverState.Reachable.cancels_sent' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.cancels_sent

/-- info: 'Contraagent.FlowDriverState.give_grows' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.give_grows

/--
info: 'Contraagent.FlowDriverState.Reachable.stuck_waits_for_no_task' depends on axioms: [propext,
 Classical.choice,
 Quot.sound]
-/
#guard_msgs in
#print axioms FlowDriverState.Reachable.stuck_waits_for_no_task

end Contraagent
