import Contraagent.Pipeline.Pipeline.Rows
import Contraagent.Dispatch.Flow.Work
import Contraagent.Dispatch.Queue.Ends

/-!
# What bounds an invocation's work

The rows the driver gives flow code of a key are at most the rows of the life of the key's
emitted rows that began in the current invocation, or, for a task a resume skipped, the rows
the life its journal row names holds (`Reachable.rows_bounded`). A life holds at most the
rows the cap of its key allows (`max_emitted`; `Reachable.capped` of `Runs/Emitted`), so
with a cap of each key the driver gives at most that many rows of the key
(`Reachable.rows_capped`).

The steps of an invocation that are not flow code's own are bounded by the tasks the graph
made in it, and the caps (`Reachable.work_bounded`). The driver counts what it gave the flow
code (`FlowDriverState.gives`: `give_gives` in `Dispatch/Flow/Work.lean`), and gave at most
one result of each of those tasks and the rows of each cap; the questions it gave are not
counted here. The queue's poll gave the driver
at most the rows of each cap. The queue was given at most those tasks, so its loop makes at
most seven rounds for each, and three for each run of a task that ended with the stop `asked`
(`Rounds.from_empty` in `Dispatch/Queue/Ends.lean`).

Flow code bounds the rest itself. The tasks the graph made are those of the task calls of flow
code that the graph took, and the flow calls are those flow code created: flow code must create
a bounded number of tasks and of flow calls. The steps this file does not count are its own and
its flow calls' ends: the calls the code of a flow call makes (a wait, a read of rows, a task
call the graph refuses), and the end of each flow call, which asyncio reports and the driver's
loop brings about (`closeStuck`, `endStuck`, `cancelRest`, `closeRest`). With no cap, a task
may emit rows for as long as it runs: neither the rows a key's life holds nor the driver's
gives are bounded.
-/

namespace Contraagent

/-- A list of keys none of which is twice, each one of `keys`, none of which is twice, is no
longer than `keys`. -/
theorem length_le_of_subset : ∀ {l keys : List Key}, l.Nodup → keys.Nodup → (∀ key ∈ l, key ∈ keys) →
    l.length ≤ keys.length := by
  intro l
  induction l with
  | nil => intro _ _ _ _; exact Nat.zero_le _
  | cons key rest ih =>
    intro keys once distinct sub
    rw [List.nodup_cons] at once
    have mem := sub key List.mem_cons_self
    have later := ih once.2 (distinct.erase key) fun other held =>
      (List.mem_erase_of_ne fun same : other = key => once.1 (by rw [← same]; exact held)).mpr
        (sub other (List.mem_cons_of_mem _ held))
    rw [List.length_erase_of_mem mem] at later
    have pos : 0 < keys.length := List.length_pos_of_mem mem
    simp only [List.length_cons]
    omega

/-- The values of a list of entries, one of each key, each at most the bound of its key, and
of a key among `keys` when it is not 0: their sum is at most the sum of the bounds of `keys`. -/
theorem sum_le_bounds (bound : Key → Nat) : ∀ {entries : List (Key × Nat)} {keys : List Key},
    (entries.map (·.1)).Nodup → keys.Nodup → (∀ entry ∈ entries, entry.2 ≤ bound entry.1 ∧ (entry.2 ≠ 0 → entry.1 ∈ keys)) →
    (entries.map (·.2)).sum ≤ (keys.map bound).sum := by
  intro entries
  induction entries with
  | nil => intro _ _ _ _; simp
  | cons entry rest ih =>
    intro keys once distinct each
    obtain ⟨key, value⟩ := entry
    rw [List.map_cons, List.nodup_cons] at once
    have head := each (key, value) List.mem_cons_self
    simp only [List.map_cons, List.sum_cons]
    by_cases zero : value = 0
    · have later := ih once.2 distinct fun e held => each e (List.mem_cons_of_mem _ held)
      omega
    · have mem : key ∈ keys := head.2 zero
      have later := ih once.2 (distinct.erase key) fun e held => by
        refine ⟨(each e (List.mem_cons_of_mem _ held)).1, fun nonzero => ?_⟩
        refine (List.mem_erase_of_ne fun same => once.1 ?_).mpr ((each e (List.mem_cons_of_mem _ held)).2 nonzero)
        show key ∈ rest.map (·.1)
        rw [← same]
        exact List.mem_map_of_mem held
      have moved := ((List.perm_cons_erase mem).map bound).sum_nat
      rw [List.map_cons, List.sum_cons] at moved
      have bounded : value ≤ bound key := head.1
      omega

/-- The value of an entry of a list with one entry of each key is the one its key looks up. -/
theorem lookup_of_mem : ∀ {entries : List (Key × Nat)} {key : Key} {value : Nat}, (entries.map (·.1)).Nodup →
    (key, value) ∈ entries → entries.lookup key = some value := by
  intro entries
  induction entries with
  | nil => intro _ _ _ held; cases held
  | cons entry rest ih =>
    intro key value once held
    obtain ⟨first, v⟩ := entry
    rw [List.map_cons, List.nodup_cons] at once
    rcases List.mem_cons.mp held with same | later
    · simp only [Prod.mk.injEq] at same
      obtain ⟨rfl, rfl⟩ := same
      simp [List.lookup]
    · have differ : key ≠ first := fun eq => once.1 (eq ▸ List.mem_map_of_mem (f := (·.1)) later)
      have miss : (key == first) = false := by simpa using differ
      simp only [List.lookup, miss]
      exact ih once.2 later

namespace PipelineState

/-- A key the queue's log tells of is the key of a task the graph holds. -/
theorem Wired.logged_key {ids : List Task} {s : PipelineState} (wired : Wired ids s) {event : QueueEvent}
    (held : event ∈ s.queue.log) : event.task.key ∈ s.graph.nodes.map (·.key) := by
  obtain ⟨node, mem, its⟩ := (wired.given.log event held).1.2.2
  have same : event.task.graphPart.key = (node.task event.task.id).key := by rw [its]
  exact List.mem_map.mpr ⟨node, mem, same.symm⟩

/-- The rows the driver gave flow code of a key: at most the rows of the life of the key's
emitted rows that began in the current invocation, when the key has a `polled` entry; at most
the count the resume gives, when the queue skipped the key's task; and none otherwise. -/
theorem Reachable.rows_bounded {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) (key : Key) :
    ((s.polled.lookup key).isSome = true ∧ ∃ life, Emitted.currentLife (s.emittedOf cfg key) = some life
        ∧ s.driver.rowsGiven key ≤ (Emitted.rowsOf life (s.emittedOf cfg key)).length)
      ∨ ((∃ result, QueueEvent.finished result ∈ s.queue.log ∧ result.stop = Stop.skipped ∧ result.task.key = key)
        ∧ s.driver.rowsGiven key ≤ s.skipCount cfg key)
      ∨ s.driver.rowsGiven key = 0 := by
  have rows := h.rows apart
  -- The rows of the current life, with a `polled` entry.
  have current : (s.polled.lookup key).isSome = true → s.driver.rowsGiven key ≤ lifeRows (s.emittedOf cfg key) →
      (s.polled.lookup key).isSome = true ∧ ∃ life, Emitted.currentLife (s.emittedOf cfg key) = some life
        ∧ s.driver.rowsGiven key ≤ (Emitted.rowsOf life (s.emittedOf cfg key)).length := by
    intro noted within
    obtain ⟨life, now⟩ := h.since.polled key noted
    refine ⟨noted, life, now, ?_⟩
    unfold lifeRows at within
    rw [now] at within
    exact within
  have given := rows.given key
  cases results : s.driver.resultsOf key with
  | nil =>
    have before := given.1 results
    by_cases noted : (s.polled.lookup key).isSome = true
    · exact Or.inl (current noted (by have := rows.polled key noted; omega))
    · have zero : s.polledOf key = 0 := by
        unfold polledOf
        cases found : s.polled.lookup key with
        | none => rfl
        | some _ => rw [found] at noted; exact absurd rfl noted
      exact Or.inr (Or.inr (by omega))
  | cons r rest =>
    have held : r ∈ s.driver.resultsOf key := by rw [results]; exact List.mem_cons_self
    have before := given.2 r held
    rcases rows.counts key r held with ⟨stop, count, _⟩ | ⟨_, within⟩
    · obtain ⟨result, mem, its, same⟩ := rows.came key r held
      exact Or.inr (Or.inl ⟨⟨result, mem, same.trans stop, its⟩, by omega⟩)
    · by_cases noted : (s.polled.lookup key).isSome = true
      · rw [noted] at within
        simp only [↓reduceIte] at within
        exact Or.inl (current noted (by omega))
      · simp only [noted, Bool.false_eq_true, ↓reduceIte] at within
        exact Or.inr (Or.inr (by omega))

/-- With a cap of the rows of each key, the rows the driver gave flow code of a key are at
most its cap. -/
theorem Reachable.rows_capped {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) (cap : Key → Nat)
    (capped : ∀ key, cfg.maxEmitted key = some (cap key)) (key : Key) : s.driver.rowsGiven key ≤ cap key := by
  have reach := h.components.emitted key
  have held : ∀ life, (Emitted.rowsOf life (s.emittedOf cfg key)).length ≤ cap key := fun life => by
    have := reach.capped life (cap key) (capped key)
    unfold Emitted.heldOf at this
    omega
  rcases h.rows_bounded apart key with ⟨_, life, _, within⟩ | ⟨⟨result, finished, skipped, its⟩, within⟩ | zero
  · exact Nat.le_trans within (held life)
  · obtain ⟨env₀, accepted⟩ := (h.starts.finished result finished skipped).2
    obtain ⟨row, found, -⟩ := queueEnv_skip s env₀ _ accepted
    rw [its] at found
    have counted : s.skipCount cfg key ≤ cap key := by
      cases life : row.life with
      | none => simp [skipCount, found, life]
      | some life' =>
        cases count : Emitted.countOf life' (s.emittedOf cfg key) with
        | none => simp [skipCount, found, life, count]
        | some n =>
          have same : s.skipCount cfg key = n := by simp [skipCount, found, life, count]
          rw [same, (reach.countOf_rows life' n count).2]
          exact held life'
    omega
  · omega

/-- A key whose rows the driver gave flow code, or the queue's poll gave the driver, is the key
of a task the graph holds. -/
theorem Reachable.rows_keyed {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) (key : Key) :
    (s.driver.rowsGiven key ≠ 0 → key ∈ s.graph.nodes.map (·.key))
      ∧ ((s.polled.lookup key).isSome = true → key ∈ s.graph.nodes.map (·.key)) := by
  have wired := h.wired apart
  have polled : (s.polled.lookup key).isSome = true → key ∈ s.graph.nodes.map (·.key) := fun noted => by
    obtain ⟨task, attempt, running, slots, mem, its⟩ := (h.rows apart).started key noted
    rw [← its]
    exact wired.logged_key mem
  refine ⟨fun nonzero => ?_, polled⟩
  rcases h.rows_bounded apart key with ⟨noted, _⟩ | ⟨⟨result, finished, _, its⟩, _⟩ | zero
  · exact polled noted
  · rw [← its]
    exact wired.logged_key finished
  · exact absurd zero nonzero

/-- What bounds an invocation's steps but flow code's own, in every state a run reaches when the
ids `uuid4` made in the current invocation do not collide and each key's rows have a cap: the
driver gave flow code at most one result of each task the graph made, and of each the rows of
its cap (of what `FlowDriverState.gives` counts, all but the questions); the queue's poll gave
the driver at most the rows of each cap; and the queue was given at most the tasks the graph
made, so its loop made at most seven rounds for each of them and three for each run of a task
that ended with the stop `asked`, which its log tells of (`askedCount`). Flow code bounds the
tasks the graph made, by its task calls, and the flow calls it creates. -/
theorem Reachable.work_bounded {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) (cap : Key → Nat)
    (capped : ∀ key, cfg.maxEmitted key = some (cap key)) :
    s.driver.given.length + s.driver.rowsGivenAll ≤ s.graph.nodes.length + ((s.graph.nodes.map (·.key)).map cap).sum
      ∧ (s.polled.map (·.2)).sum ≤ ((s.graph.nodes.map (·.key)).map cap).sum
      ∧ s.queue.known.length ≤ s.graph.nodes.length
      ∧ ∀ n now later, Rounds cfg.queue n (now, {}) (later, s.queue)
          → n ≤ 7 * s.graph.nodes.length + 3 * askedCount s.queue := by
  have wired := h.wired apart
  have parts := h.components
  have rows := h.rows apart
  have distinct := parts.graph.keys_distinct
  -- The results given are of tasks the graph made.
  have given : s.driver.given.length ≤ s.graph.nodes.length := by
    have once := h.results_once apart
    unfold FlowDriverState.resultKeys at once
    have givenOnce : s.driver.given.Nodup := once.sublist (List.sublist_append_left _ _ |>.trans (List.sublist_append_left _ _))
    have sub : ∀ key ∈ s.driver.given, key ∈ s.graph.nodes.map (·.key) := by
      intro key mem
      have kept : key ∈ s.driver.resultKeys := by
        unfold FlowDriverState.resultKeys
        exact List.mem_append_left _ (List.mem_append_left _ mem)
      obtain ⟨result, held, _, its⟩ := mem_finishedKeys.mp (wired.results.subset kept)
      rw [← its]
      exact wired.logged_key held
    have := length_le_of_subset givenOnce distinct sub
    simpa using this
  -- The rows given, of each key at most its cap, of keys of tasks the graph made.
  have rowsGiven : s.driver.rowsGivenAll ≤ ((s.graph.nodes.map (·.key)).map cap).sum := by
    unfold FlowDriverState.rowsGivenAll
    refine sum_le_bounds cap parts.driver.rowKeys_once distinct fun entry held => ?_
    have looked := lookup_of_mem parts.driver.rowKeys_once held
    have counted : s.driver.rowsGiven entry.1 = entry.2 := by simp [FlowDriverState.rowsGiven, looked]
    refine ⟨counted ▸ h.rows_capped apart cap capped entry.1, fun nonzero => ?_⟩
    exact (h.rows_keyed apart entry.1).1 (by rw [counted]; exact nonzero)
  -- The rows the poll gave, of each key at most its cap.
  have polled : (s.polled.map (·.2)).sum ≤ ((s.graph.nodes.map (·.key)).map cap).sum := by
    refine sum_le_bounds cap rows.polledOnce distinct fun entry held => ?_
    have looked := lookup_of_mem rows.polledOnce held
    have noted : (s.polled.lookup entry.1).isSome = true := by rw [looked]; rfl
    have counted : s.polledOf entry.1 = entry.2 := by simp [polledOf, looked]
    refine ⟨?_, fun _ => (h.rows_keyed apart entry.1).2 noted⟩
    rw [← counted]
    refine Nat.le_trans (rows.polled entry.1 noted) ?_
    unfold lifeRows
    split
    · exact Nat.zero_le _
    · rename_i life _
      have := (parts.emitted entry.1).capped life (cap entry.1) (capped entry.1)
      unfold Emitted.heldOf at this
      omega
  -- The ids the queue knows are of tasks the graph made.
  have known : s.queue.known.length ≤ s.graph.nodes.length := by
    have sub : ∀ id ∈ s.queue.known, id ∈ ids.map (·.id) := by
      intro id mem
      obtain ⟨task, made, its⟩ := wired.given.known id mem
      rw [← drawn_ids]
      exact List.mem_map.mpr ⟨_, made.2.1.drawn, its⟩
    have drawn := congrArg List.length h.drawn
    simp only [List.length_map, List.length_reverse, PipelineState.drawn] at drawn
    have := length_le_of_subset h.starts.knownOnce apart sub
    simp only [List.length_map] at this
    omega
  refine ⟨?_, polled, known, fun n now later run => ?_⟩
  · omega
  · have := run.from_empty
    omega

end PipelineState

/-- info: 'Contraagent.PipelineState.Reachable.rows_capped' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.rows_capped

/-- info: 'Contraagent.PipelineState.Reachable.work_bounded' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.work_bounded

end Contraagent
