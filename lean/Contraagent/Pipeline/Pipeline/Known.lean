import Contraagent.Pipeline.Pipeline.Outcomes
import Contraagent.Dispatch.Flow.Outcomes
import Contraagent.Dispatch.Queue.Told

/-!
# What the run knows of an outcome, and the flow calls that await it

Flow code reads the outcome of a notice it sent as the run knows it (`knownOutcome`): the outcome
its ticket has in the rows of its key's notices log that the run read (`knownOf`). A handing is a
row that a hook of the task appends in another process, so the run knows it only once it reads the
log: it reads a key's log to its end as it writes the notices it holds (`place`, at the task's
start, end or deferral), as it sends a notice of flow code (`notify`), as it closes the log of a
running task it cancels (`cancelOne`), and as the queue's poll reads it (`readNotices`). Each such
read tells the driver of every notice whose outcome the run knows then (`FlowDriver._decided`), which
ends every wait for it and gives the outcome to the flow code, as the item of an `Arrivals` that has
it as a source (`Pipeline/Pipeline/Arrivals.lean`). A flow call awaits an outcome through the driver (`FlowDriver.awaitOutcome`),
which waits only while the run does not know it.

`Reachable.read_within`, `Reachable.steps_learn`: the run reads at most the rows a log holds, and
within an invocation what it read only grows; so an outcome the run knows stays known
(`Learns.known`), and it is the outcome the log decided (`Reachable.known_decided`), which is final
(`Notices.Reachable.outcome_final`).

`Reachable.awaits_unknown`: in every state a run reaches, no flow call waits for an outcome that the
run knows: each wait is of a notice flow code sent in the invocation, of a key of a task the graph
holds, whose outcome the run does not know. Each step that lets the run know an outcome tells the
driver in the same step; no other step adds a wait (`FlowDriverState.Unawaited`).

`Reachable.ended_known`: once the queue's log tells of the end or the deferral of a task, the run
knows the outcome of every notice flow code sent it in the invocation, so no flow call waits for one
(`Reachable.ended_unawaited`). The run's handling of that event closes the log, writes the notices
it held and reads the log to its end (`place`), in the same step, so it decides and wakes them
(`handle_ended_known`); a notice sent after it is decided as it is sent, against the closed log
(`notify`).

`Reachable.awaited_open`: a flow call that waits for an outcome waits for a task: the notice's key
is open in the driver, its result still to come, as a wait for a result is (`KeysOnce.waits`). Its
result comes after its end or its deferral (`Contraagent.Reachable.finished_told`), which decides
the outcome. So the driver's `answerable` holds while such a wait goes on, and `closeStuck` closes
no flow call then (`Reachable.closeStuck_unawaited`): when it closes, no flow call waits for an
outcome, as none waits for a result (`FlowDriverState.Reachable.stuck_waits_for_no_task`).
`waitsForTasks`, and with it the run's close of the questions nothing else answers (`closeAsked`),
reads no wait: a wait for an outcome is answered by a task, a handing or its end, as a wait for a
result is, so these keep their statements.

The theorems that speak of the end of a task assume what the run's other theorems do: the ids
`uuid4` made in the current invocation do not collide.
-/

namespace Contraagent

namespace Notices

/-- A life that ended stays ended in every log that follows. -/
theorem lifeEnded_append {l : Nat} {L : List NoticeRow} (M : List NoticeRow) (ended : lifeEnded l L = true) :
    lifeEnded l (L ++ M) = true := by
  unfold lifeEnded at ended ⊢
  simp only [Bool.or_eq_true, decide_eq_true_eq, Bool.and_eq_true, beq_iff_eq, life_append] at ended ⊢
  rcases ended with lt | ⟨eq_, closed_⟩
  · exact .inl (by omega)
  · by_cases more : life M = 0
    · exact .inr ⟨by omega, closed_stays closed_ more⟩
    · exact .inl (by omega)

/-- A log that decides the outcome of a ticket decides one in every log that follows it. -/
theorem outcome_isSome_append {L : List NoticeRow} (M : List NoticeRow) {t : NoticeTicket}
    (decided : (outcome L t).isSome = true) : (outcome (L ++ M) t).isSome = true := by
  cases t with
  | error reason => rfl
  | ok n =>
    simp only [outcome] at decided ⊢
    by_cases any : L.any (handsNotice n) = true
    · rw [List.any_append, any, Bool.true_or]; rfl
    · rw [ite_eq_right any] at decided
      split at decided
      · rename_i notice sent
        split at decided
        · rename_i ended
          split
          · rfl
          · rw [notice_prefix (List.prefix_append L M) sent]
            simp [lifeEnded_append M ended]
        · cases decided
      · cases decided

theorem outcome_isSome_prefix {L L' : List NoticeRow} (prefix_ : L <+: L') {t : NoticeTicket}
    (decided : (outcome L t).isSome = true) : (outcome L' t).isSome = true := by
  obtain ⟨M, rfl⟩ := prefix_
  exact outcome_isSome_append M decided

end Notices

namespace PipelineState

/-! ## What a read of a notices log changes -/

theorem readOf_readNotices (s : PipelineState) (cfg : PipelineConfig) (key other : Key) :
    (s.readNotices cfg key).readOf other = if other = key then (s.noticesOf cfg key).length else s.readOf other := by
  unfold readOf readNotices
  simp only [lookup_set]
  split <;> rfl

theorem knownOf_readNotices (s : PipelineState) (cfg : PipelineConfig) (key : Key) :
    (s.readNotices cfg key).knownOf cfg key = s.noticesOf cfg key := by
  unfold knownOf
  simp only [readOf_readNotices, ↓reduceIte, readNotices_noticesOf]
  exact List.take_length

theorem knownOf_readNotices_other (s : PipelineState) (cfg : PipelineConfig) (key other : Key) (differ : other ≠ key) :
    (s.readNotices cfg key).knownOf cfg other = s.knownOf cfg other := by
  unfold knownOf
  simp only [readOf_readNotices, differ, ↓reduceIte, readNotices_noticesOf]

/-- The read leaves no wait for an outcome the run knows after it. -/
theorem readNotices_waits (s : PipelineState) (cfg : PipelineConfig) (key : Key) :
    ∀ waiter ∈ (s.readNotices cfg key).driver.outcomeWaiters, waiter ∈ s.driver.outcomeWaiters
      ∧ ((s.notes[waiter.1]?).isSome = true → (s.readNotices cfg key).knownOutcome cfg waiter.1 = none) := by
  intro waiter mem
  have := (FlowDriverState.decided_unwaits _ _ _ waiter).mp mem
  refine ⟨this.1, fun held => ?_⟩
  have notIn := this.2
  unfold knownHandles at notIn
  rw [List.mem_filter] at notIn
  have lt : waiter.1 < s.notes.length := by
    obtain ⟨note, is⟩ := Option.isSome_iff_exists.mp held
    exact (List.getElem?_eq_some_iff.mp is).1
  cases known : (s.readNotices cfg key).knownOutcome cfg waiter.1 with
  | none => rfl
  | some o =>
    exfalso
    apply notIn
    refine ⟨List.mem_range.mpr lt, ?_⟩
    show ((s.readNotices cfg key).knownOutcome cfg waiter.1).isSome = true
    rw [known]; rfl

/-! ## What the run read only grows -/

/-- `t` knows all `s` knew: each key's rows the run read in `s` are the first of those it read in
`t`, and each notice of `notes` of `s` is in `notes` of `t` at its place, with its key, and with its
ticket once it has one. -/
structure Learns (cfg : PipelineConfig) (s t : PipelineState) : Prop where
  known : ∀ key, s.knownOf cfg key <+: t.knownOf cfg key
  notes : ∀ (i : Nat) (note : FlowNotice), s.notes[i]? = some note → ∃ kept : FlowNotice, t.notes[i]? = some kept
    ∧ kept.key = note.key ∧ ∀ ticket : NoticeTicket, note.ticket = some ticket → kept.ticket = some ticket

/-- An outcome the run knows stays known. -/
theorem Learns.known_isSome {cfg : PipelineConfig} {s t : PipelineState} (h : Learns cfg s t) {i : Nat}
    (known : (s.knownOutcome cfg i).isSome = true) : (t.knownOutcome cfg i).isSome = true := by
  unfold knownOutcome at known ⊢
  split at known
  · rename_i note held
    obtain ⟨kept, at_, key, ticket⟩ := h.notes i note held
    rw [at_]
    dsimp only
    cases is : note.ticket with
    | none => rw [is] at known; cases known
    | some tk =>
      rw [is] at known
      rw [ticket tk is, key]
      exact Notices.outcome_isSome_prefix (h.known note.key) known
  · cases known

/-- The run read at most the rows each notices log holds. -/
def ReadWithin (cfg : PipelineConfig) (s : PipelineState) : Prop :=
  ∀ key, s.readOf key ≤ (s.noticesOf cfg key).length

/-- A step from `s` to `t` within an invocation, for what the run read: it keeps what `s` decided
of the notices (`NotesKept`), what the run read of each log only grows, and the run reads at most
the rows each log holds after it. -/
structure Steps (cfg : PipelineConfig) (s t : PipelineState) : Prop where
  kept : NotesKept cfg s t
  reads : ∀ key, s.readOf key ≤ t.readOf key
  within : ReadWithin cfg t

theorem Steps.trans {cfg : PipelineConfig} {s t u : PipelineState} (first : Steps cfg s t) (second : Steps cfg t u) :
    Steps cfg s u :=
  ⟨first.kept.trans second.kept, fun key => Nat.le_trans (first.reads key) (second.reads key), second.within⟩

theorem Steps.learns {cfg : PipelineConfig} {s t : PipelineState} (h : Steps cfg s t) (within : ReadWithin cfg s) :
    Learns cfg s t := by
  refine ⟨fun key => ?_, fun i note held => ?_⟩
  · unfold knownOf
    obtain ⟨added, grew⟩ := h.kept.1 key
    rw [← grew]
    have first : (s.noticesOf cfg key).take (s.readOf key)
        = ((s.noticesOf cfg key) ++ added).take (s.readOf key) := by
      rw [List.take_append_of_le_length (within key)]
    rw [first]
    have shorter := List.take_prefix (s.readOf key) ((s.noticesOf cfg key ++ added).take (t.readOf key))
    rwa [List.take_take, Nat.min_eq_left (h.reads key)] at shorter
  · obtain ⟨kept, at_, key, _, _, ticket⟩ := h.kept.2 i note held
    exact ⟨kept, at_, key, ticket⟩

/-- A step that reads nothing and appends to the logs. -/
theorem Steps.quiet {cfg : PipelineConfig} {s t : PipelineState} (kept : NotesKept cfg s t)
    (read : t.noticesRead = s.noticesRead) (within : ReadWithin cfg s) : Steps cfg s t := by
  have same : ∀ key, t.readOf key = s.readOf key := fun key => by unfold readOf; rw [read]
  refine ⟨kept, fun key => Nat.le_of_eq (same key).symm, fun key => ?_⟩
  rw [same key]
  obtain ⟨added, grew⟩ := kept.1 key
  rw [← grew, List.length_append]
  have := within key
  omega

/-- A read of a notices log. -/
theorem Steps.readNotices {cfg : PipelineConfig} {s : PipelineState} (within : ReadWithin cfg s) (key : Key) :
    Steps cfg s (s.readNotices cfg key) := by
  refine ⟨NotesKept.refl cfg s, fun other => ?_, fun other => ?_⟩
  · rw [readOf_readNotices]
    split
    · rename_i same; subst same; exact within other
    · exact Nat.le_refl _
  · rw [readOf_readNotices, readNotices_noticesOf]
    split
    · rename_i same; subst same; exact Nat.le_refl _
    · exact within other

/-- The run writes the notices it holds for a key, then reads the key's log. -/
theorem Steps.place {cfg : PipelineConfig} {s : PipelineState} (within : ReadWithin cfg s) (ended : s.LogsEnded)
    (key : Key) (fails : Bool) : Steps cfg s (s.place cfg key fails) := by
  have kept := (NotesStep.place (cfg := cfg) ended key (fails := fails)).1
  unfold PipelineState.place
  have first := Steps.quiet (t := { s with
      notices := if fails then s.notices
        else (s.withNotices cfg key fun log =>
          (placeAll (s.noticeLife cfg key) key (cfg.maxNotices key) (cfg.maxLength key) log s.notes).1).notices
      notes :=
        if fails then
          if Notices.closed (s.noticesOf cfg key) then
            decideAll (s.noticeLife cfg key) key (cfg.maxNotices key) (cfg.maxLength key) (s.noticesOf cfg key) s.notes
          else s.notes
        else (placeAll (s.noticeLife cfg key) key (cfg.maxNotices key) (cfg.maxLength key) (s.noticesOf cfg key) s.notes).2 })
    kept rfl within
  exact first.trans (Steps.readNotices first.within key)

/-! ## The waits for an outcome -/

/-- What the run holds of the waits for an outcome: it read at most the rows each log holds; and
each wait is of a notice flow code sent in the invocation, of a key of a task the graph holds, whose
outcome the run does not know. -/
structure OutcomeWaits (cfg : PipelineConfig) (s : PipelineState) : Prop where
  within : ReadWithin cfg s
  waits : ∀ waiter ∈ s.driver.outcomeWaiters, (s.notes[waiter.1]?).map (·.key) = some waiter.2.1
    ∧ waiter.2.1 ∈ s.graph.nodes.map (·.key) ∧ s.knownOutcome cfg waiter.1 = none

/-- A step that reads nothing, keeps `notes` but for new notices after them, appends to the logs,
adds no wait and keeps the graph's tasks. -/
theorem OutcomeWaits.quiet {cfg : PipelineConfig} {s t : PipelineState} (h : OutcomeWaits cfg s)
    (logs : ∀ key, s.noticesOf cfg key <+: t.noticesOf cfg key) (notes : s.notes <+: t.notes)
    (read : t.noticesRead = s.noticesRead) (waits : FlowDriverState.Unawaited s.driver t.driver)
    (graph : ∀ key ∈ s.graph.nodes.map (·.key), key ∈ t.graph.nodes.map (·.key)) : OutcomeWaits cfg t := by
  have sameRead : ∀ key, t.readOf key = s.readOf key := fun key => by unfold readOf; rw [read]
  have sameKnown : ∀ key, t.knownOf cfg key = s.knownOf cfg key := fun key => by
    unfold knownOf
    obtain ⟨added, grew⟩ := logs key
    rw [sameRead, ← grew, List.take_append_of_le_length (h.within key)]
  refine ⟨fun key => ?_, fun waiter mem => ?_⟩
  · rw [sameRead]
    obtain ⟨added, grew⟩ := logs key
    rw [← grew, List.length_append]
    have := h.within key
    omega
  · obtain ⟨keyed, held, unknown⟩ := h.waits waiter (waits waiter mem)
    obtain ⟨note, at_, -⟩ := Option.map_eq_some_iff.mp keyed
    have lt : waiter.1 < s.notes.length := (List.getElem?_eq_some_iff.mp at_).1
    have tAt : t.notes[waiter.1]? = some note := by
      obtain ⟨rest, grew⟩ := notes
      rw [← grew, List.getElem?_append_left lt]
      exact at_
    refine ⟨by rw [tAt]; rw [at_] at keyed; exact keyed, graph _ held, ?_⟩
    unfold knownOutcome at unknown ⊢
    rw [at_] at unknown
    rw [tAt]
    dsimp only at unknown ⊢
    rw [sameKnown]
    exact unknown

/-- A read of a notices log in a state whose waits are of notices of the invocation, of keys the
graph holds: no wait for an outcome the run knows stays. -/
theorem OutcomeWaits.readNotices {cfg : PipelineConfig} {s : PipelineState} (within : ReadWithin cfg s)
    (keyed : ∀ waiter ∈ s.driver.outcomeWaiters, (s.notes[waiter.1]?).map (·.key) = some waiter.2.1
      ∧ waiter.2.1 ∈ s.graph.nodes.map (·.key)) (key : Key) : OutcomeWaits cfg (s.readNotices cfg key) := by
  refine ⟨(Steps.readNotices within key).within, fun waiter mem => ?_⟩
  obtain ⟨old, unknown⟩ := readNotices_waits s cfg key waiter mem
  obtain ⟨at_, held⟩ := keyed waiter old
  refine ⟨at_, held, unknown ?_⟩
  obtain ⟨note, is, -⟩ := Option.map_eq_some_iff.mp at_
  rw [is]; rfl

/-- The run writes the notices it holds for a key, and reads its log. -/
theorem OutcomeWaits.place {cfg : PipelineConfig} {s : PipelineState} (h : OutcomeWaits cfg s) (ended : s.LogsEnded)
    (key : Key) (fails : Bool) : OutcomeWaits cfg (s.place cfg key fails) := by
  have kept := (NotesStep.place (cfg := cfg) ended key (fails := fails)).1
  unfold PipelineState.place
  refine OutcomeWaits.readNotices (fun other => ?_) (fun waiter mem => ?_) key
  · have := (Steps.quiet (t := { s with
        notices := if fails then s.notices
          else (s.withNotices cfg key fun log =>
            (placeAll (s.noticeLife cfg key) key (cfg.maxNotices key) (cfg.maxLength key) log s.notes).1).notices
        notes :=
          if fails then
            if Notices.closed (s.noticesOf cfg key) then
              decideAll (s.noticeLife cfg key) key (cfg.maxNotices key) (cfg.maxLength key) (s.noticesOf cfg key) s.notes
            else s.notes
          else (placeAll (s.noticeLife cfg key) key (cfg.maxNotices key) (cfg.maxLength key) (s.noticesOf cfg key) s.notes).2 })
      kept rfl h.within).within
    exact this other
  · obtain ⟨keyed, held, -⟩ := h.waits waiter mem
    obtain ⟨note, at_, its⟩ := Option.map_eq_some_iff.mp keyed
    obtain ⟨now, nowAt, nowKey, -⟩ := kept.2 waiter.1 note at_
    refine ⟨?_, held⟩
    exact (congrArg (Option.map (·.key)) nowAt).trans (by rw [Option.map_some, nowKey, its])

/-! ## What each step does to what the run read and to the waits -/

/-- A step from `s` to `t` within an invocation: what the run read grows (`Steps`), and the waits
for an outcome stay of notices of the invocation, of keys the graph holds, whose outcome the run
does not know. -/
structure Moves (cfg : PipelineConfig) (s t : PipelineState) : Prop where
  steps : Steps cfg s t
  waits : OutcomeWaits cfg s → OutcomeWaits cfg t

theorem Moves.trans {cfg : PipelineConfig} {s t u : PipelineState} (first : Moves cfg s t) (second : Moves cfg t u) :
    Moves cfg s u :=
  ⟨first.steps.trans second.steps, fun h => second.waits (first.waits h)⟩

/-- A step that reads nothing, keeps `notes`, the graph and the logs' rows, and adds no wait. -/
theorem Moves.quiet {cfg : PipelineConfig} {s t : PipelineState} (within : ReadWithin cfg s)
    (kept : NotesKept cfg s t) (notes : t.notes = s.notes) (read : t.noticesRead = s.noticesRead)
    (waits : FlowDriverState.Unawaited s.driver t.driver) (graph : t.graph = s.graph) : Moves cfg s t :=
  ⟨Steps.quiet kept read within, fun h => h.quiet kept.1 (by rw [notes]; exact List.prefix_refl _) read waits
    (by rw [graph]; exact fun _ held => held)⟩

theorem Moves.readNotices {cfg : PipelineConfig} {s : PipelineState} (within : ReadWithin cfg s) (key : Key) :
    Moves cfg s (s.readNotices cfg key) :=
  ⟨Steps.readNotices within key, fun h => OutcomeWaits.readNotices h.within
    (fun waiter mem => ⟨(h.waits waiter mem).1, (h.waits waiter mem).2.1⟩) key⟩

theorem Moves.place {cfg : PipelineConfig} {s : PipelineState} (within : ReadWithin cfg s) (ended : s.LogsEnded)
    (key : Key) (fails : Bool) : Moves cfg s (s.place cfg key fails) :=
  ⟨Steps.place within ended key fails, fun h => h.place ended key fails⟩

/-- The run's handling of an event of the queue reads nothing and adds no wait, or it is the run's
`place` in a state that differs from `s` in its logs' rows, which it appends to, and its emitted
rows, its markers and its `polled` entries. -/
theorem handle_cases (cfg : PipelineConfig) (env : PipelineEnv) (u : PipelineState) (ended : u.LogsEnded)
    (e : QueueEvent) :
    ((handle cfg env u e).noticesRead = u.noticesRead ∧ (handle cfg env u e).notes = u.notes
        ∧ FlowDriverState.Unawaited u.driver (handle cfg env u e).driver ∧ (handle cfg env u e).graph = u.graph)
    ∨ ∃ (y : PipelineState) (key : Key) (fails : Bool), y.noticesRead = u.noticesRead ∧ y.notes = u.notes
        ∧ y.driver = u.driver ∧ y.graph = u.graph ∧ y.LogsEnded ∧ (∀ k, u.noticesOf cfg k <+: y.noticesOf cfg k)
        ∧ handle cfg env u e = y.place cfg key fails := by
  cases e with
  | start task attempt running slots =>
    right
    simp only [handle]
    split
    · split
      · exact ⟨u.withEmitted cfg task.key (fun log => (Emitted.begin task.fingerprint log).1), task.key, env.placeFails task.key,
          rfl, rfl, rfl, rfl, ended.withEmitted cfg _ _, fun _ => List.prefix_refl _, rfl⟩
      · exact ⟨u, task.key, env.placeFails task.key, rfl, rfl, rfl, rfl, ended, fun _ => List.prefix_refl _, rfl⟩
    · split
      · exact ⟨(u.beginLife cfg task).mark task.key
            (journalRows cfg.format u.journal).length, task.key, env.placeFails task.key,
          rfl, rfl, rfl, rfl, (ended.withEmitted cfg _ _).same rfl rfl, fun _ => List.prefix_refl _, rfl⟩
      · exact ⟨u.mark task.key (journalRows cfg.format u.journal).length, task.key, env.placeFails task.key,
          rfl, rfl, rfl, rfl, ended.same rfl rfl, fun _ => List.prefix_refl _, rfl⟩
  | ended r a =>
    right
    exact ⟨((u.finishLife cfg r.task.key).withNotices cfg r.task.key Notices.close).unmarkEnded r.task.key,
      r.task.key, env.placeFails r.task.key, rfl, rfl, rfl, rfl,
      (((ended.finishLife cfg _).withNotices cfg _ _).same rfl rfl),
      fun k => (NotesStep.withNotices (cfg := cfg) (ended.finishLife cfg r.task.key) r.task.key Notices.close
        Notices.close_grows).1.1 k, rfl⟩
  | deferred task c =>
    right
    exact ⟨((u.finishLife cfg task.key).withNotices cfg task.key Notices.close).unmarkDeferred task.key,
      task.key, env.placeFails task.key, rfl, rfl, rfl, rfl,
      (((ended.finishLife cfg _).withNotices cfg _ _).same rfl rfl),
      fun k => (NotesStep.withNotices (cfg := cfg) (ended.finishLife cfg task.key) task.key Notices.close
        Notices.close_grows).1.1 k, rfl⟩
  | finished result => exact .inl ⟨rfl, rfl, FlowDriverState.followUp_unawaited _ _ _, rfl⟩
  | asked task number =>
    left
    simp only [handle]
    unfold wakeAnswered
    split <;> exact ⟨rfl, rfl, FlowDriverState.Unawaited.refl _, rfl⟩
  | queued => exact .inl ⟨rfl, rfl, FlowDriverState.Unawaited.refl _, rfl⟩
  | result => exact .inl ⟨rfl, rfl, FlowDriverState.Unawaited.refl _, rfl⟩
  | continued => exact .inl ⟨rfl, rfl, FlowDriverState.Unawaited.refl _, rfl⟩
  | duplicateKeyRefused => exact .inl ⟨rfl, rfl, FlowDriverState.Unawaited.refl _, rfl⟩
  | retry => exact .inl ⟨rfl, rfl, FlowDriverState.Unawaited.refl _, rfl⟩
  | throttle => exact .inl ⟨rfl, rfl, FlowDriverState.Unawaited.refl _, rfl⟩

theorem Moves.handle {cfg : PipelineConfig} (env : PipelineEnv) {u : PipelineState} (within : ReadWithin cfg u)
    (ended : u.LogsEnded) (e : QueueEvent) : Moves cfg u (handle cfg env u e) := by
  have kept := (NotesStep.handle (cfg := cfg) env ended e).1
  rcases handle_cases cfg env u ended e with ⟨read, notes, waits, graph⟩
    | ⟨y, key, fails, read, notes, driver, graph, yEnded, logs, is⟩
  · exact Moves.quiet within kept notes read waits graph
  · rw [is]
    have toY := Moves.quiet (t := y) within (NotesStep.grows notes logs).1 notes read
      (.of_eq (by rw [driver])) graph
    exact toY.trans (Moves.place toY.steps.within yEnded key fails)

theorem Moves.handleAll {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (u : PipelineState), ReadWithin cfg u → u.LogsEnded →
      Moves cfg u (events.foldl (PipelineState.handle cfg env) u) := by
  intro events
  induction events with
  | nil => intro u within _; exact Moves.quiet within (NotesKept.refl cfg u) rfl rfl (.refl _) rfl
  | cons e rest ih =>
    intro u within ended
    have first := Moves.handle env within ended e
    exact first.trans (ih _ first.steps.within (ended.handle cfg env e))

theorem Moves.withQueue {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (within : ReadWithin cfg s)
    (ended : s.LogsEnded) (q : QueueState) : Moves cfg s (s.withQueue cfg env q) := by
  have first := Moves.quiet (t := { s with queue := q }) within (NotesStep.same rfl rfl).1 rfl rfl (.refl _) rfl
  exact first.trans (Moves.handleAll env _ _ first.steps.within (ended.same rfl rfl))

theorem Moves.tellCancel {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (within : ReadWithin cfg s)
    (ended : s.LogsEnded) (key : Key) : Moves cfg s (s.tellCancel cfg env key) := by
  unfold PipelineState.tellCancel
  dsimp only
  have queued := Moves.withQueue env within ended (cancel (s.queueEnv cfg env) s.queue key).1
  split
  · have closed := Moves.quiet (cfg := cfg) queued.steps.within
      (NotesStep.withNotices (ended.withQueue cfg env _) key Notices.close Notices.close_grows).1 rfl rfl (.refl _) rfl
    exact (queued.trans closed).trans (Moves.readNotices closed.steps.within key)
  · exact queued

theorem Moves.cancelTask {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (within : ReadWithin cfg s)
    (ended : s.LogsEnded) (key : Key) (reason : String) : Moves cfg s (s.cancelTask cfg env key reason).1 :=
  cancelTask_induct (Moves cfg s ·) (Moves.quiet within (NotesKept.refl cfg s) rfl rfl (.refl _) rfl) fun c =>
    have first := Moves.quiet (t := { s with cancels := c }) within (NotesStep.same rfl rfl).1 rfl rfl (.refl _) rfl
    first.trans (Moves.tellCancel (s := { s with cancels := c }) env first.steps.within (ended.same rfl rfl) key)

theorem Moves.cancelOne {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (within : ReadWithin cfg s)
    (ended : s.LogsEnded) (key : Key) : Moves cfg s (s.cancelOne cfg env key) :=
  Moves.cancelTask env within ended key unawaitedReason

theorem Moves.cancelEach {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), ReadWithin cfg s → s.LogsEnded →
      Moves cfg s (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s within _; exact Moves.quiet within (NotesKept.refl cfg s) rfl rfl (.refl _) rfl
  | cons key rest ih =>
    intro s within ended
    have first := Moves.cancelOne env within ended key
    exact first.trans (ih _ first.steps.within (ended.cancelOne cfg env key))

/-- A call of the driver, with what the run gives the queue of it: what the run read grows, and
the waits stay as they should when they are as they should with the driver the call returned. -/
theorem Moves.drive {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (within : ReadWithin cfg s)
    (ended : s.LogsEnded) (driver : FlowDriverState) (made : List Task)
    (waits : OutcomeWaits cfg s → OutcomeWaits cfg (s.withDriver cfg env driver)) :
    Moves cfg s (s.drive cfg env driver made) := by
  unfold PipelineState.drive
  dsimp only
  have first : Moves cfg s (s.withDriver cfg env driver) :=
    ⟨Steps.quiet (NotesStep.same rfl rfl).1 rfl within, waits⟩
  refine first.trans ?_
  apply Moves.trans (Moves.withQueue env first.steps.within (ended.same rfl rfl) _)
  exact Moves.cancelEach env _ _ (Moves.withQueue env first.steps.within (ended.same rfl rfl) _).steps.within
    (LogsEnded.withQueue (s := s.withDriver cfg env driver) (ended.same rfl rfl) cfg env _)

/-- A call of the driver that adds no wait for an outcome. -/
theorem Moves.driveQuiet {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (within : ReadWithin cfg s)
    (ended : s.LogsEnded) {driver : FlowDriverState} (unawaited : FlowDriverState.Unawaited s.driver driver)
    (made : List Task) : Moves cfg s (s.drive cfg env driver made) :=
  Moves.drive env within ended driver made fun h =>
    h.quiet (fun _ => List.prefix_refl _) (List.prefix_refl _) rfl unawaited (fun _ held => held)

/-- A quiet step, then a read of a notices log. -/
theorem OutcomeWaits.readNotices_quiet {cfg : PipelineConfig} {s t : PipelineState} (h : OutcomeWaits cfg s)
    (logs : ∀ key, s.noticesOf cfg key <+: t.noticesOf cfg key) (notes : s.notes <+: t.notes)
    (read : t.noticesRead = s.noticesRead) (waits : FlowDriverState.Unawaited s.driver t.driver)
    (graph : ∀ key ∈ s.graph.nodes.map (·.key), key ∈ t.graph.nodes.map (·.key)) (key : Key) :
    OutcomeWaits cfg (t.readNotices cfg key) :=
  have q := h.quiet logs notes read waits graph
  OutcomeWaits.readNotices q.within (fun waiter mem => ⟨(q.waits waiter mem).1, (q.waits waiter mem).2.1⟩) key

/-- A task call's graph keeps every task the graph held. -/
theorem graphCall_keeps (s : PipelineState) (call : Option FlowCallPath) (decl : Declaration) (unit : String)
    (asked : Option Key) (after : List Key) :
    ∀ key ∈ s.graph.nodes.map (·.key), key ∈ (s.graphCall call decl unit asked after).1.nodes.map (·.key) := by
  intro key held
  unfold graphCall
  rw [addTask_nodes, List.map_append]
  exact List.mem_append_left _ held

theorem OutcomeWaits.graphed {cfg : PipelineConfig} {s : PipelineState} (h : OutcomeWaits cfg s)
    (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key)
    (made : List Task := s.made) :
    OutcomeWaits cfg { s with graph := (s.graphCall call decl unit asked after).1, made := made } :=
  h.quiet (fun _ => List.prefix_refl _) (List.prefix_refl _) rfl (.refl _) (graphCall_keeps s call decl unit asked after)

/-- A wait for an outcome that flow code begins: the driver marks it only when the run does not know
the outcome, of a notice flow code sent, of a key the graph holds. -/
theorem OutcomeWaits.awaitOutcome {cfg : PipelineConfig} {s : PipelineState} (h : OutcomeWaits cfg s) (env : PipelineEnv)
    (call : Option FlowCallPath) {i : Nat} {note : FlowNotice} (held : s.notes[i]? = some note)
    (holds : note.key ∈ s.graph.nodes.map (·.key)) :
    OutcomeWaits cfg (s.withDriver cfg env (s.driver.awaitOutcome call i note.key (s.knownOutcome cfg i).isSome).1) := by
  refine ⟨h.within, fun waiter mem => ?_⟩
  rcases FlowDriverState.awaitOutcome_marks _ _ _ _ _ waiter mem with old | ⟨unknown, handle, key⟩
  · exact h.waits waiter old
  · refine ⟨by rw [handle, held, key]; rfl, by rw [key]; exact holds, ?_⟩
    show s.knownOutcome cfg waiter.1 = none
    rw [handle]
    cases known : s.knownOutcome cfg i with
    | none => rfl
    | some o => rw [known] at unknown; cases unknown

/-- In every state a run reaches, the run read at most the rows each notices log holds, and each
wait for an outcome is of a notice flow code sent in the invocation, of a key of a task the graph
holds, whose outcome the run does not know. -/
theorem Reachable.outcomeWaits {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) : OutcomeWaits cfg s := by
  have fresh : ∀ {t : PipelineState}, t.noticesRead = [] → t.driver.outcomeWaiters = [] → OutcomeWaits cfg t :=
    fun read waits => ⟨fun key => by simp [readOf, read], fun waiter mem => by rw [waits] at mem; cases mem⟩
  induction h with
  | start => exact fresh rfl rfl
  | @called _ _ s env call decl unit asked after node reached made _ ih =>
    rw [taskCall_called made]
    have graphed := ih.graphed call decl unit asked after (env.task :: s.made)
    exact (Moves.driveQuiet env graphed.within (reached.logsEnded.same rfl rfl)
      (FlowDriverState.add_unawaited _ _ _ _) _).waits graphed
  | @refused _ _ s env call decl unit asked after why reached refused ih =>
    rw [taskCall_refused refused]
    exact ih.graphed call decl unit asked after
  | @createTop _ _ s env reached ih =>
    exact (Moves.driveQuiet env ih.within reached.logsEnded (.of_eq (t := (s.driver.create none).1) rfl) _).waits ih
  | @create _ _ s env up reached _ ih =>
    exact (Moves.driveQuiet env ih.within reached.logsEnded (.of_eq (t := (s.driver.create (some up)).1) rfl) _).waits ih
  | wait env call key reached _ ih =>
    exact (Moves.driveQuiet env ih.within reached.logsEnded (FlowDriverState.wait_unawaited _ _ _) _).waits ih
  | waited env call stop past reached ih =>
    exact (Moves.driveQuiet env ih.within reached.logsEnded (FlowDriverState.waited_unawaited _ _ _ _) _).waits ih
  | give env reached ih =>
    exact (Moves.driveQuiet env ih.within reached.logsEnded (FlowDriverState.give_unawaited _) _).waits ih
  | cancelled env call reached ih =>
    exact (Moves.driveQuiet env ih.within reached.logsEnded (FlowDriverState.cancelled_unawaits _ _).1 _).waits ih
  | ended env call how reached ih =>
    exact (Moves.driveQuiet env ih.within reached.logsEnded (FlowDriverState.ended_unawaited _ _ _) _).waits ih
  | closeStuck env ready reached ih =>
    exact (Moves.driveQuiet env ih.within reached.logsEnded (FlowDriverState.closeStuck_unawaited _ _) _).waits ih
  | endStuck env ready reached ih =>
    exact (Moves.driveQuiet env ih.within reached.logsEnded (FlowDriverState.endStuck_unawaited _ _) _).waits ih
  | cancelRest env reached ih =>
    exact (Moves.driveQuiet env ih.within reached.logsEnded (FlowDriverState.cancelRest_unawaited _) _).waits ih
  | closeRest env reached ih =>
    exact (Moves.driveQuiet env ih.within reached.logsEnded (FlowDriverState.closeRest_unawaited _) _).waits ih
  | iterate env call key reached _ ih =>
    exact (Moves.driveQuiet env ih.within reached.logsEnded (FlowDriverState.iterate_unawaited _ _ _) _).waits ih
  | nextRow env call id reached ih =>
    exact (Moves.driveQuiet env ih.within reached.logsEnded (FlowDriverState.nextRow_unawaited _ _ _) _).waits ih
  | closeRows env id reached ih =>
    exact (Moves.driveQuiet env ih.within reached.logsEnded (FlowDriverState.closeRows_unawaited _ _) _).waits ih
  | arrivals env call sources reached _ ih =>
    exact (Moves.driveQuiet env ih.within reached.logsEnded (FlowDriverState.arrivals_unawaited _ _ _ _ _) _).waits ih
  | addSource env id source reached _ ih =>
    exact (Moves.driveQuiet env ih.within reached.logsEnded (FlowDriverState.addSource_unawaited _ _ _) _).waits ih
  | nextArrival env call id reached ih =>
    exact (Moves.driveQuiet env ih.within reached.logsEnded (FlowDriverState.nextArrival_unawaited _ _ _ _) _).waits ih
  | closeArrivals env id reached ih =>
    exact (Moves.driveQuiet env ih.within reached.logsEnded (FlowDriverState.closeArrivals_unawaited _ _) _).waits ih
  | @started _ _ s env key reached _ ih =>
    exact (Moves.driveQuiet env ih.within reached.logsEnded (.of_eq (t := s.driver.started key) rfl) _).waits ih
  | iterateAsks env call key reached _ ih =>
    exact (Moves.driveQuiet env ih.within reached.logsEnded (FlowDriverState.AsksOnly.unawaited (FlowDriverState.iterateAsks_only _ _ _)) _).waits ih
  | nextAsk env call id reached ih =>
    exact (Moves.driveQuiet env ih.within reached.logsEnded (FlowDriverState.AsksOnly.unawaited (FlowDriverState.nextAsk_only _ _ _)) _).waits ih
  | closeAsks env id reached ih =>
    exact (Moves.driveQuiet env ih.within reached.logsEnded (FlowDriverState.AsksOnly.unawaited (FlowDriverState.closeAsks_only _ _)) _).waits ih
  | awaitOutcome env call i note reached held holds ih =>
    exact (Moves.drive env ih.within reached.logsEnded _ _ fun h => h.awaitOutcome env call held holds).waits ih
  | @deadline _ _ s env call seconds reached ih =>
    rcases deadline_cases cfg env s call seconds with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact (Moves.driveQuiet env ih.within reached.logsEnded
        (FlowDriverState.DeadlineOnly.unawaited (FlowDriverState.deadline_only _ _ _ _)) _).waits ih
  | @clock _ _ s env reached ih =>
    exact (Moves.driveQuiet env ih.within reached.logsEnded (.of_eq (t := s.driver.tick env.now) rfl) _).waits ih
  | @attach _ _ s env reached ih =>
    exact (Moves.driveQuiet env ih.within reached.logsEnded (driver := s.driver.attach) (fun _ mem => mem) _).waits ih
  | @dueRecorded _ _ s env reached ih =>
    exact (Moves.driveQuiet env ih.within reached.logsEnded (.of_eq (t := s.driver.dueRecorded) rfl) _).waits ih
  | readNotices key reached ih => exact (Moves.readNotices ih.within key).waits ih
  | cancelTask env key reason reached _ ih => exact (Moves.cancelTask env ih.within reached.logsEnded key reason).waits ih
  | pass env reached ih => exact (Moves.withQueue env ih.within reached.logsEnded _).waits ih
  | done env _ _ _ reached _ _ _ _ _ _ ih => exact (Moves.withQueue env ih.within reached.logsEnded _).waits ih
  | giveUp env reached ih => exact (Moves.withQueue env ih.within reached.logsEnded _).waits ih
  | take key session point reached _ _ ih =>
    exact (Moves.quiet ih.within (NotesStep.withNotices reached.logsEnded key _ (Notices.take_grows session point)).1
      rfl rfl (.refl _) rfl).waits ih
  | ask key session reached _ _ ih =>
    exact (Moves.quiet ih.within (NotesStep.withNotices reached.logsEnded key _ (Notices.ask_grows session)).1
      rfl rfl (.refl _) rfl).waits ih
  | personNotice key text reached ih =>
    exact (Moves.quiet ih.within (NotesStep.withNotices reached.logsEnded key _ (Notices.send_grows _ _ _ _)).1
      rfl rfl (.refl _) rfl).waits ih
  | handAnswer key session life number reached _ _ ih =>
    exact (Moves.quiet ih.within (NotesStep.withNotices reached.logsEnded key _ (Notices.handAnswer_grows _ _ _)).1
      rfl rfl (.refl _) rfl).waits ih
  | emit key attempt session reached _ _ ih =>
    exact (Moves.quiet ih.within (NotesStep.withEmitted _ key _).1 rfl rfl (.refl _) rfl).waits ih
  | question key attempt session same reached _ _ ih =>
    exact (Moves.quiet ih.within (NotesStep.withEmitted _ key _).1 rfl rfl (.refl _) rfl).waits ih
  | reserve key need reached _ ih =>
    exact (Moves.quiet ih.within (NotesStep.reserve _ key need).1 rfl rfl (.refl _) rfl).waits ih
  | @stop _ _ s reached ih =>
    exact (Moves.quiet (t := s.stop) ih.within (NotesStep.same rfl rfl).1 rfl rfl (.refl _) rfl).waits ih
  | settle key cost reached _ ih =>
    exact (Moves.quiet ih.within (NotesStep.settle _ key cost).1 rfl rfl (.refl _) rfl).waits ih
  | @poll _ _ s key reached _ _ ih =>
    have quiet : FlowDriverState.Unawaited s.driver (s.poll cfg key).driver ∧ (s.poll cfg key).notes = s.notes
        ∧ (s.poll cfg key).noticesRead = s.noticesRead ∧ (s.poll cfg key).graph = s.graph := by
      unfold PipelineState.poll
      split
      · exact ⟨.refl _, rfl, rfl, rfl⟩
      · split
        · exact ⟨FlowDriverState.emitted_unawaited _ _, rfl, rfl, rfl⟩
        · exact ⟨.refl _, rfl, rfl, rfl⟩
    exact (Moves.quiet ih.within (NotesStep.poll s key).1 quiet.2.1 quiet.2.2.1 quiet.1 quiet.2.2.2).waits ih
  | @pollAsk _ _ s key written reached _ _ ih =>
    have step := pollAsk_step cfg s key written
    exact (Moves.quiet ih.within (NotesStep.pollAsk reached.logsEnded key written).1 (by rw [step.shape])
      (by rw [step.shape]) (FlowDriverState.AskedOnly.unawaited step.driver) (by rw [step.shape])).waits ih
  | @answer _ _ s key number text reached ih =>
    have step := answer_step cfg s key number text
    exact (Moves.quiet ih.within (NotesStep.answer reached.logsEnded key number text).1 (by rw [step.shape])
      (by rw [step.shape]) (FlowDriverState.AskedOnly.unawaited step.driver) (by rw [step.shape])).waits ih
  | @closeAsked _ _ s env ready now lost reached ih =>
    have step := closeAsked_step cfg s env ready now lost
    exact (Moves.quiet ih.within (NotesStep.closeAsked reached.logsEnded env ready now lost).1 (by rw [step.shape])
      (by rw [step.shape]) (FlowDriverState.AskedOnly.unawaited step.driver) (by rw [step.shape])).waits ih
  | @notify _ _ s key id text reached ih =>
    have kept := (NotesStep.notify (cfg := cfg) reached.logsEnded key id text).1
    obtain ⟨ticket, notes, -⟩ := notify_appended cfg s key id text
    rcases notify_cases cfg s key id text with is | is <;> rw [is] at kept notes ⊢ <;>
      apply OutcomeWaits.readNotices_quiet ih <;>
      first
        | exact fun k => kept.1 k
        | exact ⟨_, notes.symm⟩
        | rfl
        | exact .refl _
        | exact fun _ held => held
  | resume env appending _ _ _ _ => exact fresh rfl rfl

/-- No flow call waits for an outcome that the run knows: in every state a run reaches, the outcome
of the notice of each wait is one the run does not know. -/
theorem Reachable.awaits_unknown {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) : ∀ waiter ∈ s.driver.outcomeWaiters, s.knownOutcome cfg waiter.1 = none :=
  fun waiter mem => (h.outcomeWaits.waits waiter mem).2.2

/-! ## The end of a task decides what flow code reads of its notices -/

/-- Whether an event of the queue tells of the end or the deferral of a task of `key`, as `endedKey`
reads the queue's log. -/
def _root_.Contraagent.QueueEvent.endsTask (key : Key) : QueueEvent → Bool
  | .ended result _ => result.task.key == key
  | .deferred task _ => task.key == key
  | _ => false

theorem endedKey_any (s : PipelineState) (key : Key) : s.endedKey key = s.queue.log.any (QueueEvent.endsTask key) := by
  unfold endedKey
  congr

/-- The run knows the outcome of every notice flow code sent the task of `key`. -/
def Decided (cfg : PipelineConfig) (s : PipelineState) (key : Key) : Prop :=
  ∀ (i : Nat) (note : FlowNotice), s.notes[i]? = some note → note.key = key → (s.knownOutcome cfg i).isSome = true

theorem Decided.learns {cfg : PipelineConfig} {s t : PipelineState} {key : Key} (h : Decided cfg s key)
    (learns : Learns cfg s t) (fewer : t.notes.length ≤ s.notes.length) : Decided cfg t key := by
  intro i note held its
  have lt : i < s.notes.length := Nat.lt_of_lt_of_le (List.getElem?_eq_some_iff.mp held).1 fewer
  obtain ⟨old, oldAt⟩ : ∃ old, s.notes[i]? = some old := ⟨_, List.getElem?_eq_getElem lt⟩
  obtain ⟨kept, keptAt, keptKey, -⟩ := learns.notes i old oldAt
  rw [held] at keptAt
  cases keptAt
  exact learns.known_isSome (h i old oldAt (by rw [← keptKey, its]))

theorem place_notes_length (cfg : PipelineConfig) (s : PipelineState) (key : Key) (fails : Bool) :
    (s.place cfg key fails).notes.length = s.notes.length := by
  unfold PipelineState.place
  rw [readNotices_notes]
  cases fails
  · exact (placeAll_each _ _ _ _ _ _).1
  · show (if Notices.closed (s.noticesOf cfg key) then _ else s.notes).length = _
    split
    · exact decideAll_length _ _ _ _ _ _
    · rfl

theorem handle_notes_length (cfg : PipelineConfig) (env : PipelineEnv) (u : PipelineState) (ended : u.LogsEnded)
    (e : QueueEvent) : (handle cfg env u e).notes.length = u.notes.length := by
  rcases handle_cases cfg env u ended e with ⟨_, notes, _⟩ | ⟨y, key, fails, _, notes, _, _, _, _, is⟩
  · rw [notes]
  · rw [is, place_notes_length, notes]

theorem handleAll_notes_length (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (u : PipelineState), u.LogsEnded →
      (events.foldl (PipelineState.handle cfg env) u).notes.length = u.notes.length := by
  intro events
  induction events with
  | nil => intro u _; rfl
  | cons e rest ih => intro u ended; exact (ih _ (ended.handle cfg env e)).trans (handle_notes_length cfg env u ended e)

/-- The run writes the notices it holds for `key` into a closed log and reads it: it knows the
outcome of every notice flow code sent the task. -/
theorem decided_place_closed {cfg : PipelineConfig} {u : PipelineState} (ended : u.LogsEnded)
    (tickets : TicketsSent cfg u) (key : Key) (fails : Bool) (closed : Notices.closed (u.noticesOf cfg key) = true) :
    Decided cfg (u.place cfg key fails) key := by
  intro i note held its
  have sent := (NotesStep.place (cfg := cfg) ended key (fails := fails)).2 tickets
  have closedAfter : Notices.closed ((u.place cfg key fails).noticesOf cfg key) = true := by
    cases fails
    · rw [place_noticesOf_eq ended key key, ite_eq_left rfl]
      exact placeAll_keeps (fun log => Notices.closed log = true) _ _ _ _
        (fun log id text held => by rw [Notices.notify_closed]; exact held) _ _ closed
    · rw [place_failed_noticesOf]; exact closed
  have known : (u.place cfg key fails).knownOf cfg key = (u.place cfg key fails).noticesOf cfg key := by
    unfold PipelineState.place
    exact knownOf_readNotices _ _ _
  unfold knownOutcome
  rw [held]
  dsimp only
  cases tk : note.ticket with
  | none =>
    exact absurd its ((place_unticketed cfg u key held tk).2 (.inr closed))
  | some ticket =>
    cases ticket with
    | error reason => rfl
    | ok n =>
      obtain ⟨l, at_⟩ := sent i note n held tk
      rw [its] at at_
      show (Notices.outcome ((u.place cfg key fails).knownOf cfg note.key) (.ok n)).isSome = true
      rw [its, known]
      exact Option.isSome_iff_ne_none.mpr (Notices.outcome_ended at_ (.inl closedAfter))

/-- The run's handling of the end or the deferral of a task closes the task's notices log, writes
the notices it held and reads the log: it knows the outcome of every notice flow code sent the task. -/
theorem decided_end (cfg : PipelineConfig) (env : PipelineEnv) {u : PipelineState} (ended : u.LogsEnded)
    (tickets : TicketsSent cfg u) {e : QueueEvent} {key : Key} (ends : e.endsTask key = true) :
    Decided cfg (handle cfg env u e) key := by
  cases e with
  | ended r a =>
    have its : r.task.key = key := by simpa [QueueEvent.endsTask] using ends
    subst its
    have closing := NotesStep.withNotices (cfg := cfg) (ended.finishLife cfg r.task.key) r.task.key Notices.close
      Notices.close_grows
    exact decided_place_closed (((ended.finishLife cfg _).withNotices cfg _ _).same rfl rfl) (closing.2 tickets)
      r.task.key _ (closed_after_close ended r.task.key)
  | deferred task c =>
    have its : task.key = key := by simpa [QueueEvent.endsTask] using ends
    subst its
    have closing := NotesStep.withNotices (cfg := cfg) (ended.finishLife cfg task.key) task.key Notices.close
      Notices.close_grows
    exact decided_place_closed (((ended.finishLife cfg _).withNotices cfg _ _).same rfl rfl) (closing.2 tickets)
      task.key _ (closed_after_close ended task.key)
  | _ => simp [QueueEvent.endsTask] at ends

/-- The run's handling of the events a call of the queue added: the run knows the outcome of every
notice flow code sent a task whose end or deferral one of them tells of. -/
theorem decided_handleAll (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (u : PipelineState), u.LogsEnded → ReadWithin cfg u → TicketsSent cfg u →
      ∀ key, events.any (QueueEvent.endsTask key) = true → Decided cfg (events.foldl (PipelineState.handle cfg env) u) key := by
  intro events
  induction events with
  | nil => intro u _ _ _ key told; simp at told
  | cons e rest ih =>
    intro u ended within tickets key told
    have ended' := ended.handle cfg env e
    have within' := (Moves.handle env within ended e).steps.within
    have tickets' := (NotesStep.handle (cfg := cfg) env ended e).2 tickets
    by_cases here : e.endsTask key = true
    · exact (decided_end cfg env ended tickets here).learns
        ((Moves.handleAll env rest _ within' ended').steps.learns within')
        (Nat.le_of_eq (handleAll_notes_length cfg env rest _ ended'))
    · exact ih _ ended' within' tickets' key (by simpa [here] using told)

/-- The run knows the outcome of every notice flow code sent a task whose end or deferral the
queue's log tells of. -/
def EndsDecided (cfg : PipelineConfig) (s : PipelineState) : Prop :=
  ∀ key, s.endedKey key = true → Decided cfg s key

/-- A step that keeps the queue's log and adds no notice. -/
theorem EndsDecided.learns {cfg : PipelineConfig} {s t : PipelineState} (h : EndsDecided cfg s)
    (learns : Learns cfg s t) (fewer : t.notes.length ≤ s.notes.length) (log : t.queue.log = s.queue.log) :
    EndsDecided cfg t := by
  intro key told
  rw [endedKey_any, log, ← endedKey_any] at told
  exact (h key told).learns learns fewer

theorem withQueue_notes_length (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (ended : s.LogsEnded)
    (q : QueueState) : (s.withQueue cfg env q).notes.length = s.notes.length :=
  handleAll_notes_length cfg env _ _ (ended.same rfl rfl)

theorem EndsDecided.withQueue {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (h : EndsDecided cfg s)
    (within : ReadWithin cfg s) (ended : s.LogsEnded) (tickets : TicketsSent cfg s) {q : QueueState}
    (grew : s.queue.log <:+ q.log) : EndsDecided cfg (s.withQueue cfg env q) := by
  intro key told
  rw [endedKey_any, withQueue_log, addedEvents_suffix grew, List.any_append, List.any_reverse] at told
  rcases Bool.or_eq_true_iff.mp told with added | old
  · show Decided cfg ((addedEvents s.queue q).foldl (PipelineState.handle cfg env) { s with queue := q }) key
    exact decided_handleAll cfg env _ { s with queue := q } (ended.same rfl rfl) within tickets key added
  · rw [← endedKey_any] at old
    exact (h key old).learns ((Moves.withQueue env within ended q).steps.learns within)
      (Nat.le_of_eq (withQueue_notes_length cfg env s ended q))

theorem EndsDecided.tellCancel {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (h : EndsDecided cfg s)
    (within : ReadWithin cfg s) (ended : s.LogsEnded) (tickets : TicketsSent cfg s) (key : Key) :
    EndsDecided cfg (s.tellCancel cfg env key) := by
  have queued := h.withQueue env within ended tickets (cancel_suffix (s.queueEnv cfg env) s.queue key)
  have moved := Moves.withQueue env within ended (cancel (s.queueEnv cfg env) s.queue key).1
  unfold PipelineState.tellCancel
  dsimp only
  split
  · have closing := Moves.quiet (cfg := cfg) moved.steps.within
      (NotesStep.withNotices (ended.withQueue cfg env _) key Notices.close Notices.close_grows).1 rfl rfl (.refl _) rfl
    have both := closing.trans (Moves.readNotices closing.steps.within key)
    exact queued.learns (both.steps.learns moved.steps.within) (Nat.le_refl _) rfl
  · exact queued

theorem EndsDecided.cancelTask {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (h : EndsDecided cfg s)
    (within : ReadWithin cfg s) (ended : s.LogsEnded) (tickets : TicketsSent cfg s) (key : Key) (reason : String) :
    EndsDecided cfg (s.cancelTask cfg env key reason).1 :=
  cancelTask_induct (EndsDecided cfg ·) h fun c =>
    have first := Moves.quiet (t := { s with cancels := c }) within (NotesStep.same rfl rfl).1 rfl rfl (.refl _) rfl
    EndsDecided.tellCancel (s := { s with cancels := c }) env (h.learns (first.steps.learns within) (Nat.le_refl _) rfl)
      first.steps.within (ended.same rfl rfl) tickets key

theorem EndsDecided.cancelOne {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (h : EndsDecided cfg s)
    (within : ReadWithin cfg s) (ended : s.LogsEnded) (tickets : TicketsSent cfg s) (key : Key) :
    EndsDecided cfg (s.cancelOne cfg env key) :=
  h.cancelTask env within ended tickets key unawaitedReason

theorem EndsDecided.cancelEach {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), EndsDecided cfg s → ReadWithin cfg s → s.LogsEnded → TicketsSent cfg s →
      EndsDecided cfg (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s h _ _ _; exact h
  | cons key rest ih =>
    intro s h within ended tickets
    exact ih _ (h.cancelOne env within ended tickets key) (Moves.cancelOne env within ended key).steps.within
      (ended.cancelOne cfg env key) ((NotesStep.cancelOne (cfg := cfg) env ended key).2 tickets)

/-- A call of the driver, with what the run gives the queue of it. -/
theorem EndsDecided.drive {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (h : EndsDecided cfg s)
    (within : ReadWithin cfg s) (ended : s.LogsEnded) (tickets : TicketsSent cfg s) (driver : FlowDriverState)
    (made : List Task) : EndsDecided cfg (s.drive cfg env driver made) := by
  unfold PipelineState.drive
  dsimp only
  have first : EndsDecided cfg (s.withDriver cfg env driver) := fun key told => h key told
  have queued := first.withQueue env within (ended.same rfl rfl) tickets
    (extend_suffix ((s.withDriver cfg env driver).queueEnv cfg env)
      (made.filter fun task => (newer s.driver.sent driver.sent).contains task.key) s.queue)
  exact EndsDecided.cancelEach env _ _ queued
    (Moves.withQueue (s := s.withDriver cfg env driver) env within (ended.same rfl rfl) _).steps.within
    (LogsEnded.withQueue (s := s.withDriver cfg env driver) (ended.same rfl rfl) cfg env _)
    ((NotesStep.withQueue (s := s.withDriver cfg env driver) (cfg := cfg) env (ended.same rfl rfl) _).2 tickets)

/-- A step that writes, then reads the key's log. -/
theorem Steps.quietThenRead {cfg : PipelineConfig} {s t : PipelineState} (key : Key)
    (kept : NotesKept cfg s (t.readNotices cfg key)) (read : t.noticesRead = s.noticesRead) (within : ReadWithin cfg s) :
    Steps cfg s (t.readNotices cfg key) :=
  have first : Steps cfg s t := Steps.quiet kept read within
  first.trans (Steps.readNotices first.within key)

theorem Steps.notify {cfg : PipelineConfig} {s : PipelineState} (within : ReadWithin cfg s) (ended : s.LogsEnded)
    (key : Key) (id : Option String) (text : String) : Steps cfg s (s.notify cfg key id text) := by
  have kept := (NotesStep.notify (cfg := cfg) ended key id text).1
  rcases notify_cases cfg s key id text with is | is <;> rw [is] at kept ⊢ <;> exact Steps.quietThenRead key kept rfl within

/-- A notice of flow code: the run reads the key's log as it sends it, so a notice to a task that
ended is decided as it is sent, against the closed log. -/
theorem EndsDecided.notify {cfg : PipelineConfig} {s : PipelineState} (h : EndsDecided cfg s) (within : ReadWithin cfg s)
    (ended : s.LogsEnded) (closedEnded : EndedClosed cfg s) (key : Key) (id : Option String) (text : String)
    (tickets : TicketsSent cfg (s.notify cfg key id text)) : EndsDecided cfg (s.notify cfg key id text) := by
  have learns := (Steps.notify within ended key id text).learns within
  obtain ⟨ticket, notes, holdsIff⟩ := notify_appended cfg s key id text
  intro other told i note held its
  have told' : s.endedKey other = true := by
    rw [endedKey_any] at told ⊢; rwa [notify_queue] at told
  by_cases old : i < s.notes.length
  · obtain ⟨first, firstAt⟩ : ∃ first, s.notes[i]? = some first := ⟨_, List.getElem?_eq_getElem old⟩
    obtain ⟨kept, keptAt, keptKey, -⟩ := learns.notes i first firstAt
    rw [held] at keptAt
    cases keptAt
    exact learns.known_isSome (h other told' i first firstAt (by rw [← keptKey, its]))
  · rw [notes, List.getElem?_append_right (Nat.le_of_not_lt old)] at held
    have zero : i - s.notes.length = 0 := by
      cases d : i - s.notes.length with
      | zero => rfl
      | succ k => rw [d] at held; simp at held
    rw [zero] at held
    simp only [List.getElem?_cons_zero, Option.some.injEq] at held
    subst held
    simp only at its
    subst its
    have writes : s.holds key = false := by simp [holds, told']
    have ticketed : ticket ≠ none := fun none_ => by rw [holdsIff.mp none_] at writes; cases writes
    have closed := closedEnded key told'
    have log : (s.notify cfg key id text).noticesOf cfg key
        = (Notices.notify (s.noticeLife cfg key) id text (cfg.maxNotices key) (cfg.maxLength key) (s.noticesOf cfg key)).1 := by
      rw [notify_noticesOf ended key key id text writes, ite_eq_left rfl]
    have closedAfter : Notices.closed ((s.notify cfg key id text).noticesOf cfg key) = true := by
      rw [log, Notices.notify_closed]; exact closed
    have known : (s.notify cfg key id text).knownOf cfg key = (s.notify cfg key id text).noticesOf cfg key := by
      rcases notify_cases cfg s key id text with is | is <;> rw [is] <;> exact knownOf_readNotices _ _ _
    have newAt : (s.notify cfg key id text).notes[i]? = some ⟨key, id, text, ticket⟩ := by
      rw [notes, List.getElem?_append_right (Nat.le_of_not_lt old), zero]; rfl
    unfold knownOutcome
    rw [newAt]
    dsimp only
    cases tk : ticket with
    | none => exact absurd tk ticketed
    | some t =>
      cases t with
      | error reason => rfl
      | ok n =>
        obtain ⟨l, at_⟩ := tickets _ _ n newAt tk
        show (Notices.outcome ((s.notify cfg key id text).knownOf cfg key) (.ok n)).isSome = true
        rw [known]
        exact Option.isSome_iff_ne_none.mpr (Notices.outcome_ended at_ (.inl closedAfter))

/-- In every state a run reaches, when the ids `uuid4` made in the current invocation do not
collide, the run knows the outcome of every notice flow code sent a task whose end or deferral the
queue's log tells of. -/
theorem Reachable.endsDecided {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) : EndsDecided cfg s := by
  revert apart
  induction h with
  | start => intro _ key told; simp [endedKey, initial] at told
  | @called _ ids s env call decl unit asked after node reached made _ ih =>
    intro apart
    have apart' : (ids.map (·.id)).Nodup := (List.nodup_cons.mp (by simpa using apart)).2
    rw [taskCall_called made]
    exact EndsDecided.drive (s := { s with graph := (s.graphCall call decl unit asked after).1, made := env.task :: s.made }) env (ih apart')
      reached.outcomeWaits.within reached.logsEnded reached.ticketsSent _ _
  | @refused _ _ s env call decl unit asked after why reached refused ih =>
    intro apart
    rw [taskCall_refused refused]
    exact ih apart
  | createTop env reached ih =>
    intro apart; exact (ih apart).drive env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent _ _
  | create env up reached _ ih =>
    intro apart; exact (ih apart).drive env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent _ _
  | wait env call key reached _ ih =>
    intro apart; exact (ih apart).drive env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent _ _
  | waited env call stop past reached ih =>
    intro apart; exact (ih apart).drive env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent _ _
  | give env reached ih =>
    intro apart; exact (ih apart).drive env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent _ _
  | cancelled env call reached ih =>
    intro apart; exact (ih apart).drive env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent _ _
  | ended env call how reached ih =>
    intro apart; exact (ih apart).drive env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent _ _
  | closeStuck env ready reached ih =>
    intro apart; exact (ih apart).drive env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent _ _
  | endStuck env ready reached ih =>
    intro apart; exact (ih apart).drive env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent _ _
  | cancelRest env reached ih =>
    intro apart; exact (ih apart).drive env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent _ _
  | closeRest env reached ih =>
    intro apart; exact (ih apart).drive env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent _ _
  | iterate env call key reached _ ih =>
    intro apart; exact (ih apart).drive env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent _ _
  | nextRow env call id reached ih =>
    intro apart; exact (ih apart).drive env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent _ _
  | closeRows env id reached ih =>
    intro apart; exact (ih apart).drive env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent _ _
  | arrivals env call sources reached _ ih =>
    intro apart; exact (ih apart).drive env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent _ _
  | addSource env id source reached _ ih =>
    intro apart; exact (ih apart).drive env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent _ _
  | nextArrival env call id reached ih =>
    intro apart; exact (ih apart).drive env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent _ _
  | closeArrivals env id reached ih =>
    intro apart; exact (ih apart).drive env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent _ _
  | started env key reached _ ih =>
    intro apart; exact (ih apart).drive env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent _ _
  | iterateAsks env call key reached _ ih =>
    intro apart; exact (ih apart).drive env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent _ _
  | nextAsk env call id reached ih =>
    intro apart; exact (ih apart).drive env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent _ _
  | closeAsks env id reached ih =>
    intro apart; exact (ih apart).drive env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent _ _
  | awaitOutcome env call i note reached _ _ ih =>
    intro apart; exact (ih apart).drive env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent _ _
  | @deadline _ _ s env call seconds reached ih =>
    intro apart
    rcases deadline_cases cfg env s call seconds with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih apart
    · exact (ih apart).drive env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent _ _
  | clock env reached ih =>
    intro apart; exact (ih apart).drive env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent _ _
  | attach env reached ih =>
    intro apart; exact (ih apart).drive env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent _ _
  | dueRecorded env reached ih =>
    intro apart; exact (ih apart).drive env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent _ _
  | @pass _ _ s env reached ih =>
    intro apart
    exact (ih apart).withQueue env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent
      (pass_suffix _ _ _ _)
  | @done _ _ s env id outcome waitS reached _ _ _ _ _ _ ih =>
    intro apart
    exact (ih apart).withQueue env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent
      (done_suffix _ _ _ _ _ _ _)
  | @giveUp _ _ s env reached ih =>
    intro apart
    exact (ih apart).withQueue env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent
      (giveUp_suffix _ _)
  | take key session point reached _ _ ih =>
    intro apart
    exact (ih apart).learns ((Steps.quiet (NotesStep.withNotices reached.logsEnded key _
      (Notices.take_grows session point)).1 rfl reached.outcomeWaits.within).learns reached.outcomeWaits.within)
      (Nat.le_refl _) rfl
  | ask key session reached _ _ ih =>
    intro apart
    exact (ih apart).learns ((Steps.quiet (NotesStep.withNotices reached.logsEnded key _
      (Notices.ask_grows session)).1 rfl reached.outcomeWaits.within).learns reached.outcomeWaits.within)
      (Nat.le_refl _) rfl
  | personNotice key text reached ih =>
    intro apart
    exact (ih apart).learns ((Steps.quiet (NotesStep.withNotices reached.logsEnded key _
      (Notices.send_grows _ _ _ _)).1 rfl reached.outcomeWaits.within).learns reached.outcomeWaits.within)
      (Nat.le_refl _) rfl
  | handAnswer key session life number reached _ _ ih =>
    intro apart
    exact (ih apart).learns ((Steps.quiet (NotesStep.withNotices reached.logsEnded key _
      (Notices.handAnswer_grows _ _ _)).1 rfl reached.outcomeWaits.within).learns reached.outcomeWaits.within)
      (Nat.le_refl _) rfl
  | emit key attempt session reached _ _ ih =>
    intro apart
    exact (ih apart).learns ((Steps.quiet (NotesStep.withEmitted _ key _).1 rfl reached.outcomeWaits.within).learns
      reached.outcomeWaits.within) (Nat.le_refl _) rfl
  | question key attempt session same reached _ _ ih =>
    intro apart
    exact (ih apart).learns ((Steps.quiet (NotesStep.withEmitted _ key _).1 rfl reached.outcomeWaits.within).learns
      reached.outcomeWaits.within) (Nat.le_refl _) rfl
  | reserve key need reached _ ih =>
    intro apart
    exact (ih apart).learns ((Steps.quiet (NotesStep.reserve _ key need).1 rfl reached.outcomeWaits.within).learns
      reached.outcomeWaits.within) (Nat.le_refl _) rfl
  | @stop _ _ s reached ih =>
    intro apart
    exact (ih apart).learns ((Steps.quiet (s := s) (t := s.stop) (NotesStep.same rfl rfl).1 rfl reached.outcomeWaits.within).learns
      reached.outcomeWaits.within) (Nat.le_refl _) rfl
  | settle key cost reached _ ih =>
    intro apart
    exact (ih apart).learns ((Steps.quiet (NotesStep.settle _ key cost).1 rfl reached.outcomeWaits.within).learns
      reached.outcomeWaits.within) (Nat.le_refl _) rfl
  | @poll _ _ s key reached _ _ ih =>
    intro apart
    have same : (s.poll cfg key).notes = s.notes ∧ (s.poll cfg key).noticesRead = s.noticesRead
        ∧ (s.poll cfg key).queue = s.queue := by
      unfold PipelineState.poll
      split
      · exact ⟨rfl, rfl, rfl⟩
      · split <;> exact ⟨rfl, rfl, rfl⟩
    exact (ih apart).learns ((Steps.quiet (NotesStep.poll s key).1 same.2.1 reached.outcomeWaits.within).learns
      reached.outcomeWaits.within) (Nat.le_of_eq (by rw [same.1])) (by rw [same.2.2])
  | cancelTask env key reason reached _ ih =>
    intro apart
    exact (ih apart).cancelTask env reached.outcomeWaits.within reached.logsEnded reached.ticketsSent key reason
  | readNotices key reached ih =>
    intro apart
    exact (ih apart).learns ((Steps.readNotices reached.outcomeWaits.within key).learns reached.outcomeWaits.within)
      (Nat.le_refl _) rfl
  | @pollAsk _ _ s key written reached _ _ ih =>
    intro apart
    have step := pollAsk_step cfg s key written
    exact (ih apart).learns ((Steps.quiet (NotesStep.pollAsk reached.logsEnded key written).1 (by rw [step.shape])
      reached.outcomeWaits.within).learns reached.outcomeWaits.within) (Nat.le_of_eq (by rw [step.shape]))
      (by rw [step.shape])
  | @answer _ _ s key number text reached ih =>
    intro apart
    have step := answer_step cfg s key number text
    exact (ih apart).learns ((Steps.quiet (NotesStep.answer reached.logsEnded key number text).1 (by rw [step.shape])
      reached.outcomeWaits.within).learns reached.outcomeWaits.within) (Nat.le_of_eq (by rw [step.shape]))
      (by rw [step.shape])
  | @closeAsked _ _ s env ready now lost reached ih =>
    intro apart
    have step := closeAsked_step cfg s env ready now lost
    exact (ih apart).learns ((Steps.quiet (NotesStep.closeAsked reached.logsEnded env ready now lost).1
      (by rw [step.shape]) reached.outcomeWaits.within).learns reached.outcomeWaits.within)
      (Nat.le_of_eq (by rw [step.shape])) (by rw [step.shape])
  | @notify _ _ s key id text reached ih =>
    intro apart
    exact (ih apart).notify reached.outcomeWaits.within reached.logsEnded (reached.ended_closed apart) key id text
      (Reachable.notify key id text reached).ticketsSent
  | resume env appending _ _ _ _ => intro _ key told; simp [PipelineState.resume, endedKey] at told

/-! ## What flow code reads, and the waits for it -/

/-- Decided at the end, as flow code reads it: once the queue's log tells of the end or the
deferral of the task of `key`, when the ids `uuid4` made in the current invocation do not collide,
the run knows the outcome of every notice flow code sent the task. -/
theorem Reachable.ended_known {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) {key : Key} (ended : s.endedKey key = true)
    {i : Nat} {note : FlowNotice} (held : s.notes[i]? = some note) (its : note.key = key) :
    ∃ o, s.knownOutcome cfg i = some o :=
  Option.isSome_iff_exists.mp (h.endsDecided apart key ended i note held its)

/-- No flow call waits for the outcome of a notice to a task whose end or deferral the queue's log
tells of. -/
theorem Reachable.ended_unawaited {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) :
    ∀ waiter ∈ s.driver.outcomeWaiters, s.endedKey waiter.2.1 = false := by
  intro waiter mem
  obtain ⟨keyed, _, unknown⟩ := h.outcomeWaits.waits waiter mem
  obtain ⟨note, held, its⟩ := Option.map_eq_some_iff.mp keyed
  cases told : s.endedKey waiter.2.1 with
  | false => rfl
  | true =>
    obtain ⟨o, known⟩ := h.ended_known apart told held its
    rw [known] at unknown
    cases unknown

/-- The step that ends a task wakes every flow call that waits for the outcome of a notice to it:
after the run's handling of the queue's `ended` or `deferred` event of the task, the run knows the
outcome of each notice flow code sent it, and no flow call waits for one. -/
theorem handle_end_wakes {cfg : PipelineConfig} (env : PipelineEnv) {u : PipelineState} (h : OutcomeWaits cfg u)
    (ended : u.LogsEnded) (tickets : TicketsSent cfg u) {e : QueueEvent} {key : Key} (ends : e.endsTask key = true) :
    Decided cfg (handle cfg env u e) key
      ∧ ∀ waiter ∈ (handle cfg env u e).driver.outcomeWaiters,
          ((handle cfg env u e).notes[waiter.1]?).map (·.key) ≠ some key := by
  have decided := decided_end cfg env ended tickets ends
  refine ⟨decided, fun waiter mem keyed => ?_⟩
  obtain ⟨_, _, unknown⟩ := ((Moves.handle env h.within ended e).waits h).waits waiter mem
  obtain ⟨note, held, its⟩ := Option.map_eq_some_iff.mp keyed
  have := decided waiter.1 note held its
  rw [unknown] at this
  cases this

/-- What flow code reads is what the log decided: the outcome the run knows of a notice is its
outcome in the whole log (`outcomeOf`), which is final. -/
theorem Reachable.known_decided {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) {i : Nat} {o : NoticeOutcome} (known : s.knownOutcome cfg i = some o) :
    s.outcomeOf cfg i = some o := by
  unfold knownOutcome at known
  unfold outcomeOf
  split at known
  · rename_i note held
    try rw [held]
    try dsimp only at known ⊢
    cases tk : note.ticket with
    | none => rw [tk] at known; cases known
    | some ticket =>
      rw [tk] at known
      simp only [Option.bind_some] at known ⊢
      have prefix_ : s.knownOf cfg note.key <+: s.noticesOf cfg note.key := List.take_prefix _ _
      have reached := h.components.notices note.key
      cases ticket with
      | error reason => exact known
      | ok n =>
        by_cases any : (s.knownOf cfg note.key).any (Notices.handsNotice n) = true
        · have handed : Notices.outcome (s.knownOf cfg note.key) (.ok n) = some .handed := by
            simp [Notices.outcome, any]
          rw [handed] at known
          cases known
          obtain ⟨added, grew⟩ := prefix_
          simp [Notices.outcome, ← grew, List.any_append, any]
        · have shape := known
          simp only [Notices.outcome, any, Bool.false_eq_true, ↓reduceIte] at shape
          split at shape
          · rename_i notice at_
            obtain ⟨l, flow⟩ := h.ticketsSent i note n held tk
            have same := Notices.notice_prefix prefix_ at_
            rw [flow] at same
            cases same
            exact reached.outcome_final prefix_ (fun m is => by cases is; exact ⟨l, none, at_⟩) known
          · cases shape
  · cases known

/-- A wait for an outcome counts as a wait for a task: in every state a run reaches, when the ids
`uuid4` made in the current invocation do not collide, the key of the notice of each wait is open in
the driver, its task still to give its result, as the key of each wait for a result is
(`FlowDriverState.KeysOnce.waits`). Its result comes after its end or its deferral
(`Contraagent.Reachable.finished_told`), which decides the outcome (`Reachable.ended_known`). -/
theorem Reachable.awaited_open {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) :
    ∀ waiter ∈ s.driver.outcomeWaiters, waiter.2.1 ∈ s.driver.«open» := by
  intro waiter mem
  have wired := h.wired apart
  have parts := h.components
  obtain ⟨_, graphed, _⟩ := h.outcomeWaits.waits waiter mem
  obtain ⟨node, inGraph, its⟩ := List.mem_map.mp graphed
  have queuedKey : waiter.2.1 ∈ s.driver.queuedKeys := by
    rw [← its]
    exact wired.held node inGraph
  refine FlowDriverState.open_of_queued parts.driver.keys (.inl queuedKey) ?_
  cases done : s.driver.isDone waiter.2.1 with
  | false => rfl
  | true =>
    exfalso
    obtain ⟨result, heldResult, same⟩ := List.any_eq_true.mp done
    have given := parts.driver.done_given result heldResult
    rw [show result.key = waiter.2.1 by simpa using same] at given
    have resulted : waiter.2.1 ∈ s.driver.resultKeys := by
      unfold FlowDriverState.resultKeys
      exact List.mem_append_left _ (List.mem_append_left _ given)
    obtain ⟨r, told, own, rkey⟩ := mem_finishedKeys.mp (wired.results.subset resulted)
    have endedKey : s.endedKey waiter.2.1 = true := by
      rw [endedKey_iff]
      rcases parts.queue.finished_told told own with ⟨a, endedAt⟩ | ⟨c, deferredAt⟩
      · exact .inl ⟨r, a, endedAt, rkey⟩
      · exact .inr ⟨r.task, c, deferredAt, rkey⟩
    rw [h.ended_unawaited apart waiter mem] at endedKey
    cases endedKey

/-- When the driver closes the flow calls that nothing will answer (`closeStuck`), in a state a run
reaches where the ids `uuid4` made in the current invocation do not collide, no flow call waits for
an outcome, as none waits for a task (`FlowDriverState.Reachable.stuck_waits_for_no_task`): the
driver closes only when no key is open. -/
theorem Reachable.closeStuck_unawaited {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) {ready : Bool}
    (closes : (s.driver.closeStuck ready).2 = true) : s.driver.outcomeWaiters = [] := by
  have none_open := (FlowDriverState.closeStuck_quiet closes).2.2.2.2.1
  cases waits : s.driver.outcomeWaiters with
  | nil => rfl
  | cons waiter rest =>
    have mem := h.awaited_open apart waiter (by rw [waits]; exact List.mem_cons_self)
    rw [none_open] at mem
    cases mem

end PipelineState

/-- info: 'Contraagent.PipelineState.Reachable.awaits_unknown' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.awaits_unknown

/-- info: 'Contraagent.PipelineState.Reachable.ended_known' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.ended_known

/-- info: 'Contraagent.PipelineState.Reachable.ended_unawaited' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.ended_unawaited

/-- info: 'Contraagent.PipelineState.handle_end_wakes' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.handle_end_wakes

/-- info: 'Contraagent.PipelineState.Reachable.known_decided' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.known_decided

/-- info: 'Contraagent.PipelineState.Reachable.awaited_open' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.awaited_open

/-- info: 'Contraagent.PipelineState.Reachable.closeStuck_unawaited' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.closeStuck_unawaited

end Contraagent
