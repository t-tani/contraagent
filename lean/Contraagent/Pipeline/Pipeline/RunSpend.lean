import Contraagent.Pipeline.Pipeline.Reuse
import Contraagent.Backends.Launch.RunSpend
import Contraagent.Runs.Spend.Read
import Contraagent.Runs.Spend.Charges
import Contraagent.Dispatch.Queue.Slots

/-!
# The run spend cap holds across the invocations of a run

The run's launches share one run spend cap (`RunSpend`), and the spend log (`spend.jsonl`)
records each reservation granted under it and each settle. In every state an invocation reaches,
what the run spent is what the spend log's rows charge, and the reservations held are the
`reserved` rows that no `charged` row of their key follows (`Reachable.spend_rows`): each
reservation and each settle appends its row, every byte of it, and a resume begins with the rows
it read, the charges it appended and no reservation held. A task reserves only while it holds no
reservation, so no prefix of the rows leaves two reservations of one key unsettled
(`UnsettledOnce`), and a `charged` row settles the one reservation of its key that it finds
unsettled, the last of that key. A task holds one reservation at most,
and only while it runs, for a runner settles every round's reservation before it returns; so the
reservations held at once are at most the tasks that run (`SpendKept.held_le_running`), which the
queue keeps within its size, or one when its size is 0 (`Reachable.running_le`, `Reachable.held_le`).

A settle takes what its round reported: a cost, or none when the round's cost was not known.
Its `charged` row charges the cost, or the round's reservation marked `unknown`, and under a cap
every `charged` row settles a reservation (`SpendKept.settled`, `ChargedAsSettled`): no settle
charges a round whose cost was not known less than its reservation.

So within an invocation the run spend cap changes by the reservations and settles the escrow's
theorem speaks of (`RunSpend.Steps`, `Reachable.spendSince`). When every round the invocation
settled truly cost what it reported, if it reported a cost, and at most the reservation of its key
and one overshoot `δ` (`Spends`), what the run spent stays at most the larger of what it spent as
the invocation began and the cap with an overshoot for each task the queue may run at once
(`Reachable.runSpent_le`). The overshoot `δ` is the cost of one API call of its own model, or one subagent it waits for, whose cost comes as that subagent ends, by which a launch may go
past its cost cap. The theorem takes it as a hypothesis on what each round
truly cost: what a coding agent costs is not the run's to decide. Each round is charged at most
its reservation and `δ` (`ChargedWithin.of_spends`): a round that reported its cost at that cost,
and a round whose cost was not known at its reservation.

Across the invocations of a run (`Invocations`), a resume reads as spent what the spend log
charges, with the reservation of each launch whose settle the end of the earlier invocation cut,
counted at its amount (`resume_runSpend`). So each resume begins having spent at least what the log
charged as the invocation before it ended: the cost of every launch it shows settled, and the
reservation of every launch a resume counted (`resume_spent_ge`). A run that resumes from another
begins a spend log of its own, empty, with nothing spent (`taken_runSpend`): the cap is of one run.
A launch that an end cut cost at most its reservation and `δ`, and the resume counts its
reservation alone, as a round whose cost was not known, which loses that `δ`. So, of any state of
any invocation, what the log charges, with each reservation held and `δ`, is at most the cap with
an overshoot for each task that may run at once (`Invocations.committed_le`,
`Invocations.spent_le`). What the rounds of every invocation truly cost together is at most that
and `δ` for each round whose cost was not known (`Invocations.truthSpent_le`): each such round,
one a resume counted among them, was charged its reservation `r` and cost at most `r + δ`.

Once the run spent its cap, the queue defers every task as it would begin an attempt, with the
cause `run_spend` (`queueEnv_spentOut`), and begins none (`pass_spentOut_running`): a task whose
attempt goes on runs again, but a reservation is granted nothing and changes nothing
(`reserve_spentOut`), so it launches no round. Neither a pass nor the end of a task
with a deferred outcome writes a journal row (`pass_journal`, `done_deferred_journal`), so a
later resume, which skips a task only on a row of its key that the run recorded of a finished
attempt, does not skip a task on account of a deferral, and runs it.
-/

namespace Contraagent

/-- `omega` over costs and the reservations of keys: a cost is an integer and a key a string. -/
local macro "spend_omega" : tactic =>
  `(tactic| ((try unfold Key at *); (try unfold Cost at *); omega))

namespace PipelineState

/-! ## What leaves the run spend cap and the spend log as they were -/

theorem handle_spend (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (event : QueueEvent) :
    (handle cfg env s event).runSpend = s.runSpend ∧ (handle cfg env s event).spend = s.spend := by
  cases event with
  | start task attempt running slots =>
    simp only [handle]
    split
    · split <;> exact ⟨rfl, rfl⟩
    · split <;> exact ⟨rfl, rfl⟩
  | asked task number => rw [handle_asked]; exact ⟨rfl, rfl⟩
  | _ => exact ⟨rfl, rfl⟩

theorem handleAll_spend (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState),
      (events.foldl (handle cfg env) s).runSpend = s.runSpend ∧ (events.foldl (handle cfg env) s).spend = s.spend := by
  intro events
  induction events with
  | nil => intro s; exact ⟨rfl, rfl⟩
  | cons event rest ih =>
    intro s
    obtain ⟨runSpend, spend⟩ := ih (handle cfg env s event)
    obtain ⟨runSpend₁, spend₁⟩ := handle_spend cfg env s event
    exact ⟨runSpend.trans runSpend₁, spend.trans spend₁⟩

theorem withQueue_spend (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (q : QueueState) :
    (s.withQueue cfg env q).runSpend = s.runSpend ∧ (s.withQueue cfg env q).spend = s.spend :=
  handleAll_spend cfg env _ _

/-- Whether the task of `key` runs, by the keys of the running tasks. -/
theorem runs_iff (s : PipelineState) (key : Key) : s.runs key = true ↔ key ∈ s.queue.running.map (·.task.key) := by
  unfold runs
  rw [List.any_eq_true, List.mem_map]
  simp

/-- A state `t` that holds the run spend cap and the spend log of `s`, and runs the task of every
key whose task `s` runs. -/
structure SpendFrame (s t : PipelineState) : Prop where
  runSpend : t.runSpend = s.runSpend
  spend : t.spend = s.spend
  runs : ∀ key, s.runs key = true → t.runs key = true

theorem SpendFrame.refl (s : PipelineState) : SpendFrame s s :=
  ⟨rfl, rfl, fun _ h => h⟩

theorem SpendFrame.trans {s t u : PipelineState} (first : SpendFrame s t) (second : SpendFrame t u) : SpendFrame s u :=
  ⟨second.runSpend.trans first.runSpend, second.spend.trans first.spend, fun key h => second.runs key (first.runs key h)⟩

/-- A state with the run spend cap, the spend log and the running tasks of `s`. -/
theorem SpendFrame.same {s t : PipelineState} (runSpend : t.runSpend = s.runSpend) (spend : t.spend = s.spend)
    (queue : t.queue.running = s.queue.running) : SpendFrame s t :=
  ⟨runSpend, spend, fun key h => by rw [runs_iff, queue, ← runs_iff]; exact h⟩

/-- A call of the queue that keeps the tasks that ran. -/
theorem SpendFrame.withQueue (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) {q : QueueState}
    (kept : s.queue.running <+: q.running) : SpendFrame s (s.withQueue cfg env q) := by
  obtain ⟨runSpend, spend⟩ := withQueue_spend cfg env s q
  refine ⟨runSpend, spend, fun key h => ?_⟩
  rw [runs_iff, withQueue_running] at *
  obtain ⟨e, mem, rfl⟩ := List.mem_map.mp h
  exact List.mem_map.mpr ⟨e, kept.subset mem, rfl⟩

theorem tellCancel_frame (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) :
    SpendFrame s (s.tellCancel cfg env key) := by
  have queue : (s.tellCancel cfg env key).queue.running = (cancel (s.queueEnv cfg env) s.queue key).1.running := by
    unfold PipelineState.tellCancel
    dsimp only
    split <;> exact withQueue_running _ _ _ _
  have spends : (s.tellCancel cfg env key).runSpend = s.runSpend ∧ (s.tellCancel cfg env key).spend = s.spend := by
    unfold PipelineState.tellCancel
    dsimp only
    split <;> exact withQueue_spend _ _ _ _
  refine ⟨spends.1, spends.2, fun other h => ?_⟩
  rw [runs_iff, queue, cancel_running_keys]
  rw [runs_iff] at h
  exact h

theorem cancelTask_frame (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) (reason : String) :
    SpendFrame s (s.cancelTask cfg env key reason).1 :=
  cancelTask_induct (SpendFrame s ·) (SpendFrame.refl s) fun c =>
    (⟨rfl, rfl, fun _ h => h⟩ : SpendFrame s { s with cancels := c }).trans (tellCancel_frame cfg env _ key)

theorem cancelOne_frame (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) :
    SpendFrame s (s.cancelOne cfg env key) :=
  cancelTask_frame cfg env s key unawaitedReason

theorem cancelEach_frame (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), SpendFrame s (keys.foldl (cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s; exact SpendFrame.refl s
  | cons key rest ih => intro s; exact (cancelOne_frame cfg env s key).trans (ih _)

theorem drive_frame (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (driver : FlowDriverState)
    (made : List Task) : SpendFrame s (s.drive cfg env driver made) := by
  unfold drive
  dsimp only
  refine SpendFrame.trans ?_ (cancelEach_frame cfg env _ _)
  refine SpendFrame.trans (SpendFrame.same (t := (s.withDriver cfg env driver)) rfl rfl rfl) ?_
  refine SpendFrame.withQueue cfg env _ ?_
  rw [extend_running]
  exact List.prefix_refl _

theorem taskCall_frame (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (call : Option FlowCallPath)
    (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) :
    SpendFrame s (s.taskCall cfg env call decl unit asked after) := by
  cases made : (s.graphCall call decl unit asked after).2 with
  | error why =>
    rw [taskCall_refused made]
    exact SpendFrame.same rfl rfl rfl
  | ok node =>
    rw [taskCall_called made]
    exact (SpendFrame.same (s := s) (t := { s with graph := (s.graphCall call decl unit asked after).1, made := env.task :: s.made }) rfl rfl rfl).trans
      (drive_frame cfg env _ _ _)

theorem poll_frame (cfg : PipelineConfig) (s : PipelineState) (key : Key) : SpendFrame s (s.poll cfg key) := by
  unfold PipelineState.poll
  split
  · exact SpendFrame.refl s
  · split
    · exact SpendFrame.same rfl rfl rfl
    · exact SpendFrame.refl s

/-! ## What the run keeps of its run spend cap -/

/-- No spend row is written as an empty line. -/
theorem spendRow_nonempty (format : RowFormat SpendRow) (row : SpendRow) : format.render row ≠ [] :=
  format.render_ne_nil (a := .reserved "" 0) (b := .charged "" 0 false) (by decide) row

/-- What the run keeps of its run spend cap in every state of an invocation: the spend log is one
that appends reached from an empty file, and its last line is ended; the cap is the run's; what
the run spent is what the log's rows charge, and no row charges less than nothing; the
reservations held are the reservations the rows leave unsettled, one for each key at most, each of
a task that runs, and none below 0; no prefix of the rows leaves two reservations of one key
unsettled, so each `charged` row settles the one reservation of its key; and each `charged` row
charges as a settle does: a round whose cost was not known at its reservation, and under a cap
every round settles a reservation (`ChargedAsSettled`). -/
structure SpendKept (cfg : PipelineConfig) (s : PipelineState) : Prop where
  ended : s.spend.tail = []
  reached : ∃ appended : List SpendRow, Log.Reachable s.spend (appended.map cfg.spendFormat.render)
  cap : s.runSpend.cap = cfg.maxRunSpend
  spent : s.runSpend.spent = spentOf (s.spendOf cfg)
  held : s.runSpend.held = unsettled (s.spendOf cfg)
  once : (s.runSpend.held.map (·.1)).Nodup
  running : ∀ key ∈ s.runSpend.held.map (·.1), s.runs key = true
  nonneg : s.runSpend.Nonneg
  charges : ∀ row ∈ s.spendOf cfg, 0 ≤ row.charge
  unsettledOnce : UnsettledOnce (s.spendOf cfg)
  settled : ChargedAsSettled cfg.maxRunSpend.isSome (s.spendOf cfg)

/-- A state with the run spend cap and the spend log of `s`, which runs the task of every key that
holds a reservation. -/
theorem SpendKept.kept {cfg : PipelineConfig} {s t : PipelineState} (h : SpendKept cfg s)
    (runSpend : t.runSpend = s.runSpend) (spend : t.spend = s.spend)
    (running : ∀ key ∈ s.runSpend.held.map (·.1), t.runs key = true) : SpendKept cfg t := by
  have rows : t.spendOf cfg = s.spendOf cfg := by unfold spendOf; rw [spend]
  refine ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩
  · rw [spend]; exact h.ended
  · rw [spend]; exact h.reached
  · rw [runSpend]; exact h.cap
  · rw [runSpend, rows]; exact h.spent
  · rw [runSpend, rows]; exact h.held
  · rw [runSpend]; exact h.once
  · intro key mem
    rw [runSpend] at mem
    exact running key mem
  · rw [runSpend]; exact h.nonneg
  · rw [rows]; exact h.charges
  · rw [rows]; exact h.unsettledOnce
  · rw [rows]; exact h.settled

theorem SpendKept.frame {cfg : PipelineConfig} {s t : PipelineState} (h : SpendKept cfg s) (frame : SpendFrame s t) :
    SpendKept cfg t :=
  h.kept frame.runSpend frame.spend fun key mem => frame.runs key (h.running key mem)

/-- The rows the spend log reads after a change of a log whose last line is ended. -/
theorem spendOf_change {cfg : PipelineConfig} {s : PipelineState} (ended : s.spend.tail = []) (added : List SpendRow) :
    (s.spend.changeRows cfg.spendFormat fun rows => rows ++ added).rows cfg.spendFormat = s.spendOf cfg ++ added :=
  Log.changeRows_rows _ _ ended _ (List.prefix_append _ _)

theorem reservedRows_none (key : Key) (grant : RunGrant) (none_ : ∀ amount, grant ≠ .granted (some amount)) :
    reservedRows key grant = [] := by
  cases grant with
  | granted amount =>
    cases amount with
    | none => rfl
    | some a => exact absurd rfl (none_ a)
  | waits => rfl
  | spentOut => rfl

theorem SpendKept.reserve {cfg : PipelineConfig} {s : PipelineState} (h : SpendKept cfg s) (key : Key)
    (need : Option Cost) (allowed : s.Reserves cfg key need) : SpendKept cfg (s.reserve cfg key need) := by
  obtain ⟨runs, _, fresh, needs⟩ := allowed
  have rows := spendOf_change (cfg := cfg) h.ended (reservedRows key (s.runSpend.reserve key need).2)
  have ended : (s.reserve cfg key need).spend.tail = [] := Log.changeRows_ended _ _ h.ended _
  have reached : ∃ given : List SpendRow, Log.Reachable (s.reserve cfg key need).spend (given.map cfg.spendFormat.render) := by
    obtain ⟨given, reached⟩ := h.reached
    obtain ⟨more, reached⟩ := Log.Reachable.changeRows cfg.spendFormat reached
      (fun rows => rows ++ reservedRows key (s.runSpend.reserve key need).2)
    exact ⟨given ++ more, reached⟩
  rcases RunSpend.reserve_cases s.runSpend key need with ⟨grant, is, none_⟩ | ⟨left, amount, _, positive, _, which, is⟩
  · have quiet := reservedRows_none key grant none_
    have same : (s.reserve cfg key need).runSpend = s.runSpend := by
      show (s.runSpend.reserve key need).1 = s.runSpend
      rw [is]
    have sameRows : (s.reserve cfg key need).spendOf cfg = s.spendOf cfg := by
      show (s.spend.changeRows cfg.spendFormat fun rows => rows ++ reservedRows key (s.runSpend.reserve key need).2).rows
        cfg.spendFormat = _
      rw [rows, is]
      simp only at quiet ⊢
      rw [quiet, List.append_nil]
    refine ⟨ended, reached, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩
    · rw [same]; exact h.cap
    · rw [same, sameRows]; exact h.spent
    · rw [same, sameRows]; exact h.held
    · rw [same]; exact h.once
    · rw [same]; exact h.running
    · rw [same]; exact h.nonneg
    · rw [sameRows]; exact h.charges
    · rw [sameRows]; exact h.unsettledOnce
    · rw [sameRows]; exact h.settled
  · have runSpendIs : (s.reserve cfg key need).runSpend = { s.runSpend with held := s.runSpend.held ++ [(key, amount)] } := by
      show (s.runSpend.reserve key need).1 = _
      rw [is]; rfl
    have rowsIs : (s.reserve cfg key need).spendOf cfg = s.spendOf cfg ++ [.reserved key amount] := by
      show (s.spend.changeRows cfg.spendFormat fun rows => rows ++ reservedRows key (s.runSpend.reserve key need).2).rows
        cfg.spendFormat = _
      rw [rows, is]
      rfl
    have once : ((s.runSpend.held ++ [(key, amount)]).map (·.1)).Nodup := by
      simp only [List.map_append, List.map_cons, List.map_nil]
      exact List.nodup_append.mpr ⟨h.once, List.nodup_cons.mpr ⟨by simp, List.nodup_nil⟩, fun a mem b same => by
        rw [List.mem_singleton.mp same]; intro eq; subst eq; exact fresh mem⟩
    refine ⟨ended, reached, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩
    · rw [runSpendIs]; exact h.cap
    · rw [runSpendIs, rowsIs, spentOf_append, spentOf_reserved, Int.add_zero]; exact h.spent
    · rw [runSpendIs, rowsIs, unsettled_reserved, ← h.held]
    · rw [runSpendIs]; exact once
    · intro other mem
      rw [runSpendIs] at mem
      simp only [List.map_append, List.map_cons, List.map_nil, List.mem_append, List.mem_singleton] at mem
      rcases mem with old | new
      · exact h.running other old
      · rw [new]; exact runs
    · intro held mem
      rw [runSpendIs] at mem
      simp only [List.mem_append, List.mem_singleton] at mem
      rcases mem with old | new
      · exact h.nonneg held old
      · rw [new]
        rcases which with needIs | ⟨_, all⟩
        · exact needs amount needIs
        · show (0 : Cost) ≤ amount
          rw [all]; unfold Cost at *; omega
    · rw [rowsIs]
      intro row mem
      rcases List.mem_append.mp mem with old | new
      · exact h.charges row old
      · rw [List.mem_singleton.mp new]; exact Int.le_refl _
    · rw [rowsIs]
      exact h.unsettledOnce.snoc (by rw [unsettled_reserved, ← h.held]; exact once)
    · rw [rowsIs]; exact h.settled.reserved key amount

/-- What a settle that may settle charges is at least nothing, and its `charged` row charges as a
settle does. -/
theorem SpendKept.settleRow {cfg : PipelineConfig} {s : PipelineState} (h : SpendKept cfg s) {key : Key}
    {reported : Option Cost} (allowed : s.Settles cfg key reported) :
    0 ≤ s.runSpend.charge key reported
      ∧ ChargedAsSettled cfg.maxRunSpend.isSome (s.spendOf cfg ++ [s.chargedRow key reported]) := by
  refine ⟨?_, h.settled.charged key _ _ (fun unknown => ?_) (fun capped => ?_)⟩
  · cases reported with
    | some cost => exact allowed.2.2.1 cost rfl
    | none =>
      show 0 ≤ reservationOf key s.runSpend.held
      unfold reservationOf
      cases found : s.runSpend.held.lookup key with
      | none => exact Int.le_refl _
      | some amount => exact h.nonneg _ (Contraagent.mem_held_of_lookup _ _ _ found)
  · cases reported with
    | some _ => cases unknown
    | none => show reservationOf key s.runSpend.held = _; rw [h.held]
  · rcases allowed.2.2.2 with none_ | held
    · rw [h.cap] at none_; rw [none_] at capped; cases capped
    · rw [← h.held]; exact held

theorem SpendKept.settle {cfg : PipelineConfig} {s : PipelineState} (h : SpendKept cfg s) (key : Key)
    (reported : Option Cost) (allowed : s.Settles cfg key reported) : SpendKept cfg (s.settle cfg key reported) := by
  have rows : (s.settle cfg key reported).spendOf cfg = s.spendOf cfg ++ [s.chargedRow key reported] :=
    spendOf_change (cfg := cfg) h.ended [s.chargedRow key reported]
  obtain ⟨nonnegCharge, settled⟩ := h.settleRow allowed
  have sub : ((s.runSpend.held.filter (·.1 != key)).map (·.1)).Sublist (s.runSpend.held.map (·.1)) :=
    List.filter_sublist.map _
  refine ⟨Log.changeRows_ended _ _ h.ended _, ?_, h.cap, ?_, ?_, ?_, ?_, ?_, ?_, ?_, by rw [rows]; exact settled⟩
  · obtain ⟨given, reached⟩ := h.reached
    obtain ⟨more, reached⟩ := Log.Reachable.changeRows cfg.spendFormat reached
      (fun rows => rows ++ [s.chargedRow key reported])
    exact ⟨given ++ more, reached⟩
  · show s.runSpend.spent + s.runSpend.charge key reported = _
    rw [rows, spentOf_append, chargedRow, spentOf_charged, h.spent]
  · show s.runSpend.held.filter (·.1 != key) = _
    rw [rows, chargedRow, unsettled_charged_of_nodup _ _ _ _ (by rw [← h.held]; exact h.once), ← h.held]
  · exact h.once.sublist sub
  · intro other mem
    exact h.running other (sub.subset mem)
  · intro held mem
    exact h.nonneg held (List.mem_filter.mp mem).1
  · rw [rows]
    intro row mem
    rcases List.mem_append.mp mem with old | new
    · exact h.charges row old
    · rw [List.mem_singleton.mp new]; exact nonnegCharge
  · rw [rows]; exact h.unsettledOnce.charged key _ _

/-- The spend log as a resume reads it, of a log whose last line is ended: the rows it read, and
the row the run was appending as the invocation ended when every byte of it reached the disk, its
newline perhaps not. -/
def cutSpendRow (cfg : PipelineConfig) (env : PipelineEnv) : List SpendRow :=
  match env.spendCut with
  | none => []
  | some (row, written) => if (cfg.spendFormat.render row).length ≤ written then [row] else []

theorem spendRead_rows {cfg : PipelineConfig} {s : PipelineState} (env : PipelineEnv) (ended : s.spend.tail = []) :
    (s.spendRead cfg env).rows cfg.spendFormat = s.spendOf cfg ++ cutSpendRow cfg env := by
  unfold spendRead cutSpendRow
  cases cut : env.spendCut with
  | none =>
    simp only [Option.map_none, Option.toList_none, Option.getD_none, List.append_nil]
    rw [show s.spend.append [] 0 = s.spend by simp [Log.append], Log.endLine_ended ended]
    rfl
  | some pair =>
    obtain ⟨row, written⟩ := pair
    simp only [Option.map_some, Option.toList_some, Option.getD_some]
    exact Log.rows_cut_ended cfg.spendFormat s.spend ended row (spendRow_nonempty _ row) written

theorem spendRead_ended (cfg : PipelineConfig) (s : PipelineState) (env : PipelineEnv) :
    (s.spendRead cfg env).tail = [] :=
  Log.endLine_tail _

/-- The rows the spend log reads after a resume: those it read, then the charges of the
reservations they left unsettled. -/
theorem resume_spendOf (cfg : PipelineConfig) (env : PipelineEnv) (appending : Option TaskResult) (s : PipelineState) :
    (s.resume cfg env appending).spendOf cfg
      = (s.spendRead cfg env).rows cfg.spendFormat ++ chargeUnsettled ((s.spendRead cfg env).rows cfg.spendFormat) := by
  show ((s.spendRead cfg env).changeRows cfg.spendFormat fun rows => rows ++ chargeUnsettled rows).rows cfg.spendFormat = _
  exact Log.changeRows_rows _ _ (spendRead_ended cfg s env) _ (List.prefix_append _ _)

/-- A resume begins the run spend cap with the cap of the run, what the rows it read charge and
the reservation of each launch those rows leave unsettled, counted at its amount, and no
reservation held. -/
theorem resume_runSpend (cfg : PipelineConfig) (env : PipelineEnv) (appending : Option TaskResult) (s : PipelineState) :
    (s.resume cfg env appending).runSpend
      = { cap := cfg.maxRunSpend,
          spent := spentOf ((s.spendRead cfg env).rows cfg.spendFormat)
            + ((unsettled ((s.spendRead cfg env).rows cfg.spendFormat)).map (·.2)).sum } := by
  rw [← spentOf_chargeUnsettled, ← resume_spendOf cfg env appending s]
  rfl

/-- The spend log as a resume reads it: what it read, and the row the run was appending as the
invocation ended when every byte of it reached the disk, which is a row a change the run makes
appends (`CutWrites`). -/
theorem cutSpendRow_cases {cfg : PipelineConfig} {s : PipelineState} {env : PipelineEnv} {appending : Option TaskResult}
    (cut : s.CutWrites cfg env appending) :
    cutSpendRow cfg env = [] ∨ ∃ row, cutSpendRow cfg env = [row] ∧ s.SpendNext cfg row := by
  unfold cutSpendRow
  cases spendCut : env.spendCut with
  | none => exact Or.inl rfl
  | some pair =>
    obtain ⟨row, written⟩ := pair
    dsimp only
    split
    · rename_i whole
      exact Or.inr ⟨row, rfl, cut.2.2.2.2.1 row written spendCut whole⟩
    · exact Or.inl rfl

/-- What a resume reads of the spend log reads first what the log read as the invocation ended. -/
theorem resume_spend_prefix {cfg : PipelineConfig} {s : PipelineState} (h : SpendKept cfg s) (env : PipelineEnv)
    (appending : Option TaskResult) : s.spendOf cfg <+: (s.resume cfg env appending).spendOf cfg := by
  rw [resume_spendOf, spendRead_rows env h.ended, List.append_assoc]
  exact List.prefix_append _ _

/-- The reservations a resume reads as unsettled are none below 0. -/
theorem unsettled_cut_nonneg {cfg : PipelineConfig} {s : PipelineState} (h : SpendKept cfg s) {env : PipelineEnv}
    {appending : Option TaskResult} (cut : s.CutWrites cfg env appending) :
    ∀ held ∈ unsettled (s.spendOf cfg ++ cutSpendRow cfg env), 0 ≤ held.2 := by
  rcases cutSpendRow_cases cut with none_ | ⟨row, one, next⟩
  · rw [none_, List.append_nil, ← h.held]
    exact h.nonneg
  · rw [one]
    rcases next with ⟨key, need, allowed, is⟩ | ⟨key, reported, _, rfl⟩
    · cases grant : (s.runSpend.reserve key need).2 with
      | granted amount =>
        cases amount with
        | none => rw [grant] at is; cases is
        | some a =>
          rw [grant] at is
          simp only [reservedRows, List.cons.injEq, and_true] at is
          subst is
          rw [unsettled_reserved, ← h.held]
          intro held mem
          rcases List.mem_append.mp mem with old | new
          · exact h.nonneg held old
          · rw [List.mem_singleton.mp new]
            obtain ⟨left, _, positive, _, which, _⟩ := RunSpend.reserve_le_free s.runSpend key need a grant
            rcases which with needIs | ⟨_, all⟩
            · exact allowed.2.2.2 a needIs
            · show (0 : Cost) ≤ a
              rw [all]; unfold Cost at *; omega
      | waits => rw [grant] at is; cases is
      | spentOut => rw [grant] at is; cases is
    · rw [PipelineState.chargedRow, unsettled_charged, ← h.held]
      intro held mem
      exact h.nonneg held ((settleLast_sublist key _).subset mem)

/-- No prefix of the rows a resume reads of the spend log leaves two reservations of one key
unsettled: the row the run was appending as the invocation ended is the reservation of a task that
held none, or a settle. -/
theorem unsettledOnce_cut {cfg : PipelineConfig} {s : PipelineState} (h : SpendKept cfg s) {env : PipelineEnv}
    {appending : Option TaskResult} (cut : s.CutWrites cfg env appending) :
    UnsettledOnce (s.spendOf cfg ++ cutSpendRow cfg env) := by
  rcases cutSpendRow_cases cut with none_ | ⟨row, one, next⟩
  · rw [none_, List.append_nil]; exact h.unsettledOnce
  · rw [one]
    rcases next with ⟨key, need, allowed, is⟩ | ⟨key, reported, _, rfl⟩
    · cases grant : (s.runSpend.reserve key need).2 with
      | granted amount =>
        cases amount with
        | none => rw [grant] at is; cases is
        | some a =>
          rw [grant] at is
          simp only [reservedRows, List.cons.injEq, and_true] at is
          subst is
          refine h.unsettledOnce.snoc ?_
          rw [unsettled_reserved, ← h.held]
          simp only [List.map_append, List.map_cons, List.map_nil]
          exact List.nodup_append.mpr ⟨h.once, List.nodup_cons.mpr ⟨by simp, List.nodup_nil⟩, fun b mem c same => by
            rw [List.mem_singleton.mp same]; intro eq; subst eq; exact allowed.2.2.1 mem⟩
      | waits => rw [grant] at is; cases is
      | spentOut => rw [grant] at is; cases is
    · exact h.unsettledOnce.charged key _ _

/-- The `charged` rows of the rows a resume reads of the spend log charge as settles do: the row the
run was appending as the invocation ended is the reservation of a task, or a settle that may
settle. -/
theorem settled_cut {cfg : PipelineConfig} {s : PipelineState} (h : SpendKept cfg s) {env : PipelineEnv}
    {appending : Option TaskResult} (cut : s.CutWrites cfg env appending) :
    ChargedAsSettled cfg.maxRunSpend.isSome (s.spendOf cfg ++ cutSpendRow cfg env) := by
  rcases cutSpendRow_cases cut with none_ | ⟨row, one, next⟩
  · rw [none_, List.append_nil]; exact h.settled
  · rw [one]
    rcases next with ⟨key, need, _, is⟩ | ⟨key, reported, allowed, rfl⟩
    · cases grant : (s.runSpend.reserve key need).2 with
      | granted amount =>
        cases amount with
        | none => rw [grant] at is; cases is
        | some a =>
          rw [grant] at is
          simp only [reservedRows, List.cons.injEq, and_true] at is
          subst is
          exact h.settled.reserved key a
      | waits => rw [grant] at is; cases is
      | spentOut => rw [grant] at is; cases is
    · exact (h.settleRow allowed).2

/-- A run that resumes from another begins its own spend log, empty, and the run spend cap over it with
nothing spent and no reservation held (`taken`). -/
theorem taken_spendOf (cfg : PipelineConfig) (env : PipelineEnv) (appending : Option TaskResult) (s : PipelineState) :
    (s.resume cfg env appending true).spendOf cfg = [] := rfl

theorem taken_runSpend (cfg : PipelineConfig) (env : PipelineEnv) (appending : Option TaskResult) (s : PipelineState) :
    (s.resume cfg env appending true).runSpend = { cap := cfg.maxRunSpend } := rfl

theorem taken_spendKept (cfg : PipelineConfig) (env : PipelineEnv) (appending : Option TaskResult) (s : PipelineState) :
    SpendKept cfg (s.resume cfg env appending true) := by
  have rows := taken_spendOf cfg env appending s
  have runSpend := taken_runSpend cfg env appending s
  refine ⟨rfl, ⟨[], .start⟩, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩
  · rw [runSpend]
  · rw [runSpend, rows]; rfl
  · rw [runSpend, rows]; rfl
  · rw [runSpend]; exact List.nodup_nil
  · intro _ mem; rw [runSpend] at mem; cases mem
  · intro _ mem; rw [runSpend] at mem; cases mem
  · intro _ mem; rw [rows] at mem; cases mem
  · rw [rows]; exact UnsettledOnce.nil
  · rw [rows]; exact ChargedAsSettled.nil _

theorem resume_spendKept (cfg : PipelineConfig) (env : PipelineEnv) (appending : Option TaskResult) (s : PipelineState)
    (h : SpendKept cfg s) (cut : s.CutWrites cfg env appending) : SpendKept cfg (s.resume cfg env appending) := by
  have runSpend := resume_runSpend cfg env appending s
  have spend : (s.resume cfg env appending).spend
      = (s.spendRead cfg env).changeRows cfg.spendFormat fun rows => rows ++ chargeUnsettled rows := rfl
  refine ⟨by rw [spend]; exact Log.changeRows_ended _ _ (spendRead_ended cfg s env) _, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩
  · rw [spend]
    obtain ⟨given, reached⟩ := h.reached
    have cutReached : ∃ more : List SpendRow, Log.Reachable (s.spendRead cfg env) (more.map cfg.spendFormat.render) := by
      unfold spendRead
      cases env.spendCut with
      | none =>
        refine ⟨given, ?_⟩
        exact (reached.append [] 0 (fun _ no => nomatch no)).ended |> fun r => by simpa using r
      | some pair =>
        refine ⟨given ++ [pair.1], ?_⟩
        rw [List.map_append]
        exact (reached.append _ _ (cfg.spendFormat.plain_each [pair.1])).ended
    obtain ⟨more, cutReached⟩ := cutReached
    obtain ⟨added, reached⟩ := Log.Reachable.changeRows cfg.spendFormat cutReached
      (fun rows => rows ++ chargeUnsettled rows)
    exact ⟨more ++ added, reached⟩
  · rw [runSpend]
  · rw [runSpend, resume_spendOf, spentOf_chargeUnsettled]
  · rw [runSpend, resume_spendOf, unsettled_chargeUnsettled]
  · rw [runSpend]; exact List.nodup_nil
  · rw [runSpend]; intro _ mem; cases mem
  · rw [runSpend]; intro _ mem; cases mem
  · rw [resume_spendOf, spendRead_rows env h.ended]
    intro row mem
    rcases List.mem_append.mp mem with read | charged
    · rcases List.mem_append.mp read with old | new
      · exact h.charges row old
      · rcases cutSpendRow_cases cut with none_ | ⟨cutRow, one, next⟩
        · rw [none_] at new; cases new
        · rw [one, List.mem_singleton] at new
          subst new
          rcases next with ⟨key, need, _, is⟩ | ⟨key, reported, allowed, rfl⟩
          · cases grant : (s.runSpend.reserve key need).2 with
            | granted amount =>
              cases amount with
              | none => rw [grant] at is; cases is
              | some a =>
                rw [grant] at is
                simp only [reservedRows, List.cons.injEq, and_true] at is
                rw [← is]; exact Int.le_refl _
            | waits => rw [grant] at is; cases is
            | spentOut => rw [grant] at is; cases is
          · exact (h.settleRow allowed).1
    · obtain ⟨held, inHeld, rfl⟩ := List.mem_map.mp charged
      exact unsettled_cut_nonneg h cut held (List.mem_reverse.mp inHeld)
  · rw [resume_spendOf, spendRead_rows env h.ended]
    exact (unsettledOnce_cut h cut).chargeUnsettled
  · rw [resume_spendOf, spendRead_rows env h.ended]
    exact (settled_cut h cut).chargeUnsettled (unsettledOnce_cut h cut)

/-- A task's end, when its runner settled every round's reservation before it returned: the task
that ended held no reservation, so every reservation held is still of a task that runs. -/
theorem SpendKept.done {cfg : PipelineConfig} {s : PipelineState} (h : SpendKept cfg s) (env : PipelineEnv)
    (id : String) (outcome : Outcome) (waitS : Duration)
    (settled : ∀ e ∈ s.queue.running, e.task.id = id → e.task.key ∉ s.runSpend.held.map (·.1)) :
    SpendKept cfg (s.withQueue cfg env (Contraagent.done cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS)) := by
  obtain ⟨runSpend, spend⟩ := withQueue_spend cfg env s
    (Contraagent.done cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS)
  refine h.kept runSpend spend fun key mem => ?_
  have was := h.running key mem
  rw [runs_iff] at was ⊢
  obtain ⟨e, inRunning, rfl⟩ := List.mem_map.mp was
  rw [withQueue_running]
  rcases done_running cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS with same | fewer
  · rw [same]; exact List.mem_map.mpr ⟨e, inRunning, rfl⟩
  · rw [fewer]
    refine List.mem_map.mpr ⟨e, List.mem_filter.mpr ⟨inRunning, ?_⟩, rfl⟩
    by_cases its : e.task.id = id
    · exact absurd mem (settled e inRunning its)
    · simpa using its

/-! ## The reservations held are at most the tasks that run -/

theorem lookup_of_key {α : Type} : ∀ (l : List (Key × α)) (key : Key), key ∈ l.map (·.1) → ∃ v, l.lookup key = some v
  | [], _, mem => nomatch mem
  | (k, v) :: rest, key, mem => by
    simp only [List.lookup]
    by_cases same : key = k
    · subst same; exact ⟨v, by simp⟩
    · have differ : (key == k) = false := by simpa using same
      rw [differ]
      have : key ∈ rest.map (·.1) := by
        rcases List.mem_cons.mp mem with is | later
        · exact absurd is same
        · exact later
      exact lookup_of_key rest key this

theorem held_of_lookup {α : Type} : ∀ (l : List (Key × α)) (key : Key) (v : α), l.lookup key = some v → (key, v) ∈ l
  | [], _, _, found => nomatch found
  | (k, w) :: rest, key, v, found => by
    simp only [List.lookup] at found
    by_cases same : key = k
    · subst same
      simp only [beq_self_eq_true, Option.some.injEq] at found
      subst found
      exact List.mem_cons_self
    · have differ : (key == k) = false := by simpa using same
      rw [differ] at found
      exact List.mem_cons_of_mem _ (held_of_lookup rest key v found)

/-- The reservations held are at most the tasks that run: one for each key at most, each of a
task that runs. -/
theorem SpendKept.held_le_running {cfg : PipelineConfig} {s : PipelineState} (h : SpendKept cfg s) :
    s.runSpend.held.length ≤ s.queue.running.length := by
  have sub : s.runSpend.held.map (·.1) ⊆ s.queue.running.map (·.task.key) := by
    intro key mem
    exact (runs_iff s key).mp (h.running key mem)
  have := h.once.length_le_of_subset sub
  simpa using this

/-- The reservations held are at most the tasks the queue may run at once. -/
theorem SpendKept.held_le {cfg : PipelineConfig} {s : PipelineState} (h : SpendKept cfg s)
    (queue : Contraagent.Reachable cfg.queue s.queue) : s.runSpend.held.length ≤ cfg.queue.most :=
  Nat.le_trans h.held_le_running queue.running_le

/-! ## The charges of an invocation -/

/-- Every `charged` row of `rows`, from the row numbered `start` on, charges at most the reservation
of its key that the rows before it leave unsettled, and `δ`. Rows whose rounds spend as a coding
agent does (`Spends`) and whose charges are those of settles are such rows (`ChargedWithin.of_spends`). -/
def ChargedWithin (δ : Cost) (rows : List SpendRow) (start : Nat) : Prop :=
  ∀ i key cost unknown amount, start ≤ i → rows[i]? = some (.charged key cost unknown) →
    (unsettled (rows.take i)).lookup key = some amount → cost ≤ amount + δ

/-- Rows whose `charged` rows charge as settles do, and whose rounds each cost what they reported or
at most their reservation and `δ`, charge each round at most its reservation and `δ`: a round that
reported its cost is charged that cost, and one whose cost was not known its reservation. -/
theorem ChargedWithin.of_spends {δ : Cost} {truth : Nat → Cost} {rows : List SpendRow} {start : Nat} {capped : Bool}
    (overshoot : 0 ≤ δ) (settled : ChargedAsSettled capped rows) (spends : Spends δ truth rows start) :
    ChargedWithin δ rows start := by
  intro i key cost unknown amount from_ at_ found
  obtain ⟨pre, length⟩ := take_concat_prefix at_
  obtain ⟨told, within⟩ := spends (rows.take i) key cost unknown (by rw [length]; exact from_) pre
  cases unknown with
  | false => rw [told rfl, length]; rw [length] at within; exact within amount found
  | true =>
    have := (settled (rows.take i) key cost true pre).1 rfl
    rw [reservationOf, found] at this
    simp only [Option.getD_some] at this
    rw [this]; unfold Cost at *; omega

theorem ChargedWithin.prefix {δ : Cost} {rows more : List SpendRow} {start : Nat} (h : ChargedWithin δ more start)
    (pre : rows <+: more) : ChargedWithin δ rows start := by
  intro i key cost unknown amount from_ at_ held
  have lt : i < rows.length := by
    rcases Nat.lt_or_ge i rows.length with lt | ge
    · exact lt
    · rw [List.getElem?_eq_none ge] at at_
      cases at_
  obtain ⟨tail, rfl⟩ := pre
  apply h i key cost unknown amount from_
  · rw [List.getElem?_append_left lt]; exact at_
  · rw [List.take_append_of_le_length (Nat.le_of_lt lt)]; exact held

theorem ChargedWithin.mono {δ : Cost} {rows : List SpendRow} {start later : Nat} (h : ChargedWithin δ rows start)
    (le : start ≤ later) : ChargedWithin δ rows later :=
  fun i key cost unknown amount from_ => h i key cost unknown amount (Nat.le_trans le from_)

/-- A `charged` row after the rows `rows` costs at most the reservation they leave unsettled of its
key, and `δ`. -/
theorem ChargedWithin.last {δ : Cost} {more rows : List SpendRow} {start : Nat} {key : Key} {cost amount : Cost}
    {unknown : Bool} (h : ChargedWithin δ more start) (pre : rows ++ [.charged key cost unknown] <+: more)
    (from_ : start ≤ rows.length) (held : (unsettled rows).lookup key = some amount) : cost ≤ amount + δ := by
  obtain ⟨tail, rfl⟩ := pre
  apply h rows.length key cost unknown amount from_
  · simp
  · rw [List.append_assoc, List.take_left' rfl]
    exact held

/-! ## In every state of an invocation -/

/-- What an invocation keeps of the run spend cap, from the state `began` it began with: what
`SpendKept` says; the spend log reads the rows it read as the invocation began first; the
invocation began with no reservation held; and, under a cap, when every `charged` row the
invocation wrote costs at most the reservation of its key and `δ`, the run spend cap went from
`began` to `s` by reservations and settles of the escrow (`RunSpend.Steps`), with at most as many
reservations held at once as the queue may run tasks. -/
structure SpendSince (cfg : PipelineConfig) (δ : Cost) (began s : PipelineState) : Prop where
  kept : SpendKept cfg s
  grows : began.spendOf cfg <+: s.spendOf cfg
  unheld : began.runSpend.held = []
  beganCap : began.runSpend.cap = cfg.maxRunSpend
  steps : ∀ c, cfg.maxRunSpend = some c → ∀ more, s.spendOf cfg <+: more →
    ChargedWithin δ more (began.spendOf cfg).length → RunSpend.Steps δ cfg.queue.most began.runSpend s.runSpend

theorem SpendFrame.spendOf_eq {cfg : PipelineConfig} {s t : PipelineState} (frame : SpendFrame s t) :
    t.spendOf cfg = s.spendOf cfg := by
  unfold PipelineState.spendOf; rw [frame.spend]

theorem SpendSince.frame {cfg : PipelineConfig} {δ : Cost} {began s t : PipelineState} (h : SpendSince cfg δ began s)
    (frame : SpendFrame s t) : SpendSince cfg δ began t := by
  refine ⟨h.kept.frame frame, ?_, h.unheld, h.beganCap, fun c capped more pre within => ?_⟩
  · rw [frame.spendOf_eq]; exact h.grows
  · rw [frame.runSpend]
    exact h.steps c capped more (by rw [frame.spendOf_eq] at pre; exact pre) within

theorem SpendSince.fresh (cfg : PipelineConfig) (δ : Cost) (s : PipelineState) (kept : SpendKept cfg s)
    (unheld : s.runSpend.held = []) : SpendSince cfg δ s s :=
  ⟨kept, List.prefix_refl _, unheld, kept.cap, fun _ _ _ _ _ => .done _⟩

theorem SpendSince.done {cfg : PipelineConfig} {δ : Cost} {began s : PipelineState} (h : SpendSince cfg δ began s)
    (env : PipelineEnv) (id : String) (outcome : Outcome) (waitS : Duration)
    (settled : ∀ e ∈ s.queue.running, e.task.id = id → e.task.key ∉ s.runSpend.held.map (·.1)) :
    SpendSince cfg δ began
      (s.withQueue cfg env (Contraagent.done cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS)) := by
  obtain ⟨runSpend, spend⟩ := withQueue_spend cfg env s
    (Contraagent.done cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS)
  have rows : (s.withQueue cfg env (Contraagent.done cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS)).spendOf cfg
      = s.spendOf cfg := by unfold spendOf; rw [spend]
  refine ⟨h.kept.done env id outcome waitS settled, by rw [rows]; exact h.grows, h.unheld, h.beganCap,
    fun c capped more pre within => ?_⟩
  rw [runSpend]
  exact h.steps c capped more (by rw [rows] at pre; exact pre) within

theorem SpendSince.reserve {cfg : PipelineConfig} {δ : Cost} {began s : PipelineState} (h : SpendSince cfg δ began s)
    (key : Key) (need : Option Cost) (allowed : s.Reserves cfg key need)
    (queue : Contraagent.Reachable cfg.queue s.queue) : SpendSince cfg δ began (s.reserve cfg key need) := by
  have kept := h.kept.reserve key need allowed
  have rows : (s.reserve cfg key need).spendOf cfg = s.spendOf cfg ++ reservedRows key (s.runSpend.reserve key need).2 :=
    spendOf_change (cfg := cfg) h.kept.ended _
  refine ⟨kept, by rw [rows]; exact h.grows.trans (List.prefix_append _ _), h.unheld, h.beganCap,
    fun c capped more pre within => ?_⟩
  have earlier := h.steps c capped more ((rows ▸ List.prefix_append _ _ : s.spendOf cfg <+: _).trans pre) within
  exact earlier.reserve_last key need allowed.2.2.2 (kept.held_le queue)

theorem SpendSince.settle {cfg : PipelineConfig} {δ : Cost} {began s : PipelineState} (h : SpendSince cfg δ began s)
    (key : Key) (reported : Option Cost) (allowed : s.Settles cfg key reported) :
    SpendSince cfg δ began (s.settle cfg key reported) := by
  have rows : (s.settle cfg key reported).spendOf cfg = s.spendOf cfg ++ [s.chargedRow key reported] :=
    spendOf_change (cfg := cfg) h.kept.ended _
  refine ⟨h.kept.settle key reported allowed, by rw [rows]; exact h.grows.trans (List.prefix_append _ _), h.unheld,
    h.beganCap,
    fun c capped more pre within => ?_⟩
  rw [rows] at pre
  have earlier := h.steps c capped more ((List.prefix_append _ _).trans pre) within
  have heldKey : key ∈ s.runSpend.held.map (·.1) := by
    rcases allowed.2.2.2 with none_ | held
    · rw [h.kept.cap, capped] at none_; cases none_
    · exact held
  obtain ⟨amount, found⟩ := lookup_of_key s.runSpend.held key heldKey
  have within' : s.runSpend.charge key reported ≤ amount + δ :=
    within.last pre h.grows.length_le (by rw [← h.kept.held]; exact found)
  exact earlier.settle_last key amount _ reported found (fun cost is => by rw [is]; rfl) within'

/-- In every state a run reaches, what an invocation keeps of the run spend cap from the state it
began with, as `SpendSince` says. -/
theorem Reachable.spendSince {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (δ : Cost) (h : Reachable cfg began ids s) : SpendSince cfg δ began s := by
  induction h with
  | start =>
    exact SpendSince.fresh cfg δ _
      ⟨rfl, ⟨[], .start⟩, rfl, rfl, rfl, List.nodup_nil, fun _ mem => (nomatch mem), fun _ mem => (nomatch mem),
        fun _ mem => (nomatch mem), UnsettledOnce.nil, ChargedAsSettled.nil _⟩ rfl
  | called env call decl unit asked after _ _ _ _ ih => exact ih.frame (taskCall_frame cfg env _ call decl unit asked after)
  | refused env call decl unit asked after _ _ _ ih => exact ih.frame (taskCall_frame cfg env _ call decl unit asked after)
  | createTop env _ ih => exact ih.frame (drive_frame cfg env _ _ _)
  | create env _ _ _ ih => exact ih.frame (drive_frame cfg env _ _ _)
  | wait env _ _ _ _ ih => exact ih.frame (drive_frame cfg env _ _ _)
  | give env _ ih => exact ih.frame (drive_frame cfg env _ _ _)
  | cancelled env _ _ ih => exact ih.frame (drive_frame cfg env _ _ _)
  | ended env _ _ _ ih => exact ih.frame (drive_frame cfg env _ _ _)
  | closeStuck env _ _ ih => exact ih.frame (drive_frame cfg env _ _ _)
  | endStuck env _ _ ih => exact ih.frame (drive_frame cfg env _ _ _)
  | cancelRest env _ ih => exact ih.frame (drive_frame cfg env _ _ _)
  | closeRest env _ ih => exact ih.frame (drive_frame cfg env _ _ _)
  | iterate env _ _ _ _ ih => exact ih.frame (drive_frame cfg env _ _ _)
  | nextRow env _ _ _ ih => exact ih.frame (drive_frame cfg env _ _ _)
  | closeRows env _ _ ih => exact ih.frame (drive_frame cfg env _ _ _)
  | arrivals env _ _ _ _ ih => exact ih.frame (drive_frame cfg env _ _ _)
  | addSource env _ _ _ _ ih => exact ih.frame (drive_frame cfg env _ _ _)
  | nextArrival env _ _ _ ih => exact ih.frame (drive_frame cfg env _ _ _)
  | closeArrivals env _ _ ih => exact ih.frame (drive_frame cfg env _ _ _)
  | started env _ _ _ ih => exact ih.frame (drive_frame cfg env _ _ _)
  | pass env _ ih => exact ih.frame (SpendFrame.withQueue cfg env _ (pass_running_prefix _ _ _ _))
  | done env id outcome waitS _ _ _ _ _ settled _ ih => exact ih.done env id outcome waitS settled
  | giveUp env _ ih =>
    exact ih.frame (SpendFrame.withQueue cfg env _ (by rw [giveUp_running]; exact List.prefix_refl _))
  | take _ _ _ _ _ _ ih => exact ih.frame (SpendFrame.same rfl rfl rfl)
  | ask _ _ _ _ _ ih => exact ih.frame (SpendFrame.same rfl rfl rfl)
  | emit _ _ _ _ _ _ ih => exact ih.frame (SpendFrame.same rfl rfl rfl)
  | poll key _ _ _ ih => exact ih.frame (poll_frame cfg _ key)
  | reserve key need reached allowed ih => exact ih.reserve key need allowed reached.components.queue
  | stop reached ih => exact ih.frame ⟨rfl, rfl, fun _ h => h⟩
  | settle key reported _ allowed ih => exact ih.settle key reported allowed
  | personNotice _ _ _ ih => exact ih.frame (SpendFrame.same rfl rfl rfl)
  | notify key id text _ ih =>
    exact ih.frame (by rcases notify_cases cfg _ key id text with is | is <;> rw [is] <;> exact SpendFrame.same rfl rfl rfl)
  | question _ _ _ _ _ _ _ ih => exact ih.frame (SpendFrame.same rfl rfl rfl)
  | @pollAsk _ _ s key written _ _ _ ih =>
    exact ih.frame (by rw [(pollAsk_step cfg s key written).shape]; exact SpendFrame.same rfl rfl rfl)
  | handAnswer _ _ _ _ _ _ _ ih => exact ih.frame (SpendFrame.same rfl rfl rfl)
  | @answer _ _ s key number text _ ih =>
    exact ih.frame (by rw [(answer_step cfg s key number text).shape]; exact SpendFrame.same rfl rfl rfl)
  | @closeAsked _ _ s env ready now lost _ ih =>
    exact ih.frame (by rw [(closeAsked_step cfg s env ready now lost).shape]; exact SpendFrame.same rfl rfl rfl)
  | iterateAsks env _ _ _ _ ih => exact ih.frame (drive_frame cfg env _ _ _)
  | nextAsk env _ _ _ ih => exact ih.frame (drive_frame cfg env _ _ _)
  | closeAsks env _ _ ih => exact ih.frame (drive_frame cfg env _ _ _)
  | awaitOutcome env _ _ _ _ _ _ ih => exact ih.frame (drive_frame cfg env _ _ _)
  | @deadline _ _ s env call seconds _ ih =>
    rcases deadline_cases cfg env s call seconds with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact ih.frame (drive_frame cfg env _ _ _)
  | clock env _ ih => exact ih.frame (drive_frame cfg env _ _ _)
  | attach env _ ih => exact ih.frame (drive_frame cfg env _ _ _)
  | dueRecorded env _ ih => exact ih.frame (drive_frame cfg env _ _ _)
  | readNotices _ _ ih => exact ih.frame ⟨rfl, rfl, fun _ runs => runs⟩
  | cancelTask env key reason _ _ ih => exact ih.frame (cancelTask_frame cfg env _ key reason)
  | @resume _ _ s taken env appending _ _ cut ih =>
    cases taken with
    | false =>
      exact SpendSince.fresh cfg δ _ (resume_spendKept cfg env appending s ih.kept cut) (by rw [resume_runSpend])
    | true => exact SpendSince.fresh cfg δ _ (taken_spendKept cfg env appending s) (by rw [taken_runSpend])

/-- In every state a run reaches, what the run spent is what the spend log's rows charge, and the
reservations held are the reservations the rows leave unsettled: the `reserved` rows that no
`charged` row of their key follows. -/
theorem Reachable.spend_rows {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) :
    s.runSpend.spent = spentOf (s.spendOf cfg) ∧ s.runSpend.held = unsettled (s.spendOf cfg)
      ∧ ∀ key amount, (key, amount) ∈ s.runSpend.held ↔
        ∃ before after, s.spendOf cfg = before ++ .reserved key amount :: after
          ∧ ∀ cost unknown, SpendRow.charged key cost unknown ∉ after := by
  have kept := (h.spendSince 0).kept
  refine ⟨kept.spent, kept.held, fun key amount => ?_⟩
  rw [kept.held]
  exact mem_unsettled _ kept.unsettledOnce key amount

/-- In every state a run reaches, the reservations held are at most the tasks the queue may run
at once: one for each task that runs, at most. -/
theorem Reachable.held_le {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) : s.runSpend.held.length ≤ cfg.queue.most :=
  (h.spendSince 0).kept.held_le h.components.queue

/-- Within an invocation, when every `charged` row the invocation wrote charges at most the
reservation of its key and `δ`, what is committed stays at most the larger of what the run spent
as the invocation began and the cap with `δ` for each task the queue may run at once. -/
theorem Reachable.committed_le_charged {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (c δ : Cost) (capped : cfg.maxRunSpend = some c)
    (overshoot : 0 ≤ δ) (within : ChargedWithin δ (s.spendOf cfg) (began.spendOf cfg).length) :
    s.runSpend.committed δ ≤ max began.runSpend.spent (c + δ * cfg.queue.most) := by
  have since := h.spendSince δ
  have steps := since.steps c capped (s.spendOf cfg) (List.prefix_refl _) within
  have nonneg : began.runSpend.Nonneg := by intro held mem; rw [since.unheld] at mem; cases mem
  obtain ⟨le, _, _⟩ := steps.committed_le c (by rw [since.beganCap, capped]) overshoot nonneg
  have start : began.runSpend.committed δ = began.runSpend.spent := by
    simp [RunSpend.committed, since.unheld]
  rw [start] at le
  exact le


/-- Within an invocation, the run spend cap holds, but for one overshoot of each task the queue
may run at once: when every round the invocation settled truly cost what it reported, or reported
no cost, and cost at most the reservation of its key and `δ` (`Spends`), what is committed, and so
what the run spent, stays at most the larger of what the run spent as the invocation began and
the cap with `δ` for each task the queue may run at once (`QueueConfig.most`). -/
theorem Reachable.committed_le {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (c δ : Cost) (capped : cfg.maxRunSpend = some c) (overshoot : 0 ≤ δ)
    (truth : Nat → Cost) (spends : Spends δ truth (s.spendOf cfg) (began.spendOf cfg).length) :
    s.runSpend.committed δ ≤ max began.runSpend.spent (c + δ * cfg.queue.most) :=
  h.committed_le_charged c δ capped overshoot
    (ChargedWithin.of_spends overshoot (h.spendSince δ).kept.settled spends)

/-- Within an invocation, the run spend cap holds, but for one overshoot of each task the queue
may run at once: when every round the invocation settled truly cost what it reported, or reported
no cost, and cost at most the reservation of its key and `δ` (`Spends`), what the run spent stays
at most the larger of what it spent as the invocation began and the cap with `δ` for each task the
queue may run at once. What the run spent counts each round that reported its cost at that cost,
and each round whose cost was not known at its reservation. -/
theorem Reachable.runSpent_le {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (c δ : Cost) (capped : cfg.maxRunSpend = some c) (overshoot : 0 ≤ δ)
    (truth : Nat → Cost) (spends : Spends δ truth (s.spendOf cfg) (began.spendOf cfg).length) :
    s.runSpend.spent ≤ max began.runSpend.spent (c + δ * cfg.queue.most) :=
  Int.le_trans (RunSpend.spent_le_committed _ δ overshoot (h.spendSince δ).kept.nonneg)
    (h.committed_le c δ capped overshoot truth spends)


/-! ## Across the invocations of a run -/

/-- What a resume reads as spent is at least what the spend log charged as the earlier invocation
ended: the cost of every launch the log shows settled, in that invocation and every earlier one,
and the reservation of every launch that an earlier resume counted at its reservation. -/
theorem resume_spent_ge {cfg : PipelineConfig} {s : PipelineState} (h : SpendKept cfg s) (env : PipelineEnv)
    (appending : Option TaskResult) (cut : s.CutWrites cfg env appending) :
    spentOf (s.spendOf cfg) ≤ (s.resume cfg env appending).runSpend.spent := by
  rw [resume_runSpend, spendRead_rows env h.ended]
  have cutNonneg : 0 ≤ spentOf (cutSpendRow cfg env) := by
    rcases cutSpendRow_cases cut with none_ | ⟨row, one, next⟩
    · rw [none_]; exact Int.le_refl _
    · rw [one]
      rcases next with ⟨key, need, _, is⟩ | ⟨key, cost, allowed, rfl⟩
      · cases grant : (s.runSpend.reserve key need).2 with
        | granted amount =>
          cases amount with
          | none => rw [grant] at is; cases is
          | some a =>
            rw [grant] at is
            simp only [reservedRows, List.cons.injEq, and_true] at is
            rw [← is, spentOf_reserved]
            exact Int.le_refl _
        | waits => rw [grant] at is; cases is
        | spentOut => rw [grant] at is; cases is
      · rw [PipelineState.chargedRow, spentOf_charged]; exact (h.settleRow allowed).1
  have heldNonneg := costs_nonneg ((unsettled (s.spendOf cfg ++ cutSpendRow cfg env)).map (·.2)) fun x mem => by
    obtain ⟨held, inHeld, rfl⟩ := List.mem_map.mp mem
    exact unsettled_cut_nonneg h cut held inHeld
  show spentOf (s.spendOf cfg) ≤ spentOf (s.spendOf cfg ++ cutSpendRow cfg env)
    + ((unsettled (s.spendOf cfg ++ cutSpendRow cfg env)).map (·.2)).sum
  rw [spentOf_append]
  unfold Cost at *; omega

/-- The state an invocation began with is one it reaches. -/
theorem Invocations.reachable {cfg : PipelineConfig} {done : List (PipelineState × List Task × PipelineState)}
    {began : PipelineState} (chain : Invocations cfg done began) : Reachable cfg began [] began := by
  cases chain with
  | first => exact .start
  | resumed env appending _ reached running cut => exact .resume env appending reached running cut

/-- Within an invocation, what the spend log charges only grows: each row it appends charges no
less than nothing. -/
theorem Reachable.spentOf_grows {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) : spentOf (began.spendOf cfg) ≤ spentOf (s.spendOf cfg) :=
  spentOf_le_of_prefix (h.spendSince 0).grows (h.spendSince 0).kept.charges

/-- A resume reads as spent at most the larger of what the run had committed as the earlier
invocation ended and the cap with `δ` for each task the queue may run at once: a launch that the
end cut is counted at its reservation, a settle whose row reached the disk at its cost, which is
at most its reservation and `δ` when its row says so, and a reservation whose row reached the
disk at an amount that fit what was free. -/
theorem resume_spent_le {cfg : PipelineConfig} {s : PipelineState} (h : SpendKept cfg s) (env : PipelineEnv)
    (appending : Option TaskResult) (cut : s.CutWrites cfg env appending) (c δ : Cost) (capped : cfg.maxRunSpend = some c)
    (overshoot : 0 ≤ δ) {more : List SpendRow} {start : Nat} (pre : (s.resume cfg env appending).spendOf cfg <+: more)
    (from_ : start ≤ (s.spendOf cfg).length) (within : ChargedWithin δ more start) :
    (s.resume cfg env appending).runSpend.spent ≤ max (s.runSpend.committed δ) (c + δ * cfg.queue.most) := by
  have extra : 0 ≤ δ * (cfg.queue.most : Int) := Int.mul_nonneg overshoot (Int.natCast_nonneg _)
  have read : (s.resume cfg env appending).runSpend.spent
      = spentOf (s.spendOf cfg ++ cutSpendRow cfg env) + ((unsettled (s.spendOf cfg ++ cutSpendRow cfg env)).map (·.2)).sum := by
    rw [resume_runSpend, spendRead_rows env h.ended]
  have cap : s.runSpend.cap = some c := by rw [h.cap, capped]
  have committed := RunSpend.committed_eq s.runSpend δ
  have heldLength : 0 ≤ δ * (s.runSpend.held.length : Int) := Int.mul_nonneg overshoot (Int.natCast_nonneg _)
  rw [read]
  rcases cutSpendRow_cases cut with none_ | ⟨row, one, next⟩
  · rw [none_, List.append_nil, ← h.held, ← h.spent]
    have := Int.le_max_left (s.runSpend.committed δ) (c + δ * cfg.queue.most)
    unfold RunSpend.reserved at committed
    spend_omega
  · rw [one]
    rcases next with ⟨key, need, allowed, is⟩ | ⟨key, reported, allowed, rfl⟩
    · cases grant : (s.runSpend.reserve key need).2 with
      | granted amount =>
        cases amount with
        | none => rw [grant] at is; cases is
        | some a =>
          rw [grant] at is
          simp only [reservedRows, List.cons.injEq, and_true] at is
          subst is
          obtain ⟨left, free, _, le, _, _⟩ := RunSpend.reserve_le_free s.runSpend key need a grant
          have leftIs : left = c - s.runSpend.spent - s.runSpend.reserved := by
            rw [RunSpend.free, cap] at free
            simp only [Option.map_some, Option.some.injEq] at free
            spend_omega
          rw [spentOf_append, spentOf_reserved, unsettled_reserved, ← h.held, ← h.spent]
          simp only [List.map_append, List.map_cons, List.map_nil, List.sum_append, List.sum_cons, List.sum_nil]
          unfold RunSpend.reserved at leftIs
          have := Int.le_max_right (s.runSpend.committed δ) (c + δ * cfg.queue.most)
          spend_omega
      | waits => rw [grant] at is; cases is
      | spentOut => rw [grant] at is; cases is
    · have heldKey : key ∈ s.runSpend.held.map (·.1) := by
        rcases allowed.2.2.2 with none_ | held
        · rw [cap] at none_; cases none_
        · exact held
      obtain ⟨amount, found⟩ := lookup_of_key s.runSpend.held key heldKey
      have cutPre : s.spendOf cfg ++ [s.chargedRow key reported] <+: more := by
        refine List.IsPrefix.trans ?_ pre
        rw [resume_spendOf, spendRead_rows env h.ended, one]
        exact List.prefix_append _ _
      have costLe : s.runSpend.charge key reported ≤ amount + δ :=
        within.last cutPre from_ (by rw [← h.held]; exact found)
      obtain ⟨_, lower⟩ := RunSpend.settle_committed s.runSpend key amount _ δ reported overshoot h.nonneg
        found (fun cost is => by rw [is]; rfl) costLe
      have settled := RunSpend.committed_eq (s.runSpend.settle key reported) δ
      have settledLength : 0 ≤ δ * ((s.runSpend.settle key reported).held.length : Int) :=
        Int.mul_nonneg overshoot (Int.natCast_nonneg _)
      rw [PipelineState.chargedRow, spentOf_append, spentOf_charged,
        unsettled_charged_of_nodup _ _ _ _ (by rw [← h.held]; exact h.once), ← h.held, ← h.spent]
      have : (s.runSpend.settle key reported).reserved = ((s.runSpend.held.filter (·.1 != key)).map (·.2)).sum := rfl
      have := Int.le_max_left (s.runSpend.committed δ) (c + δ * cfg.queue.most)
      simp only [RunSpend.settle_spent] at settled
      spend_omega

/-- Of every invocation of a run, under a cap: when every `charged` row the spend log reads, of
any invocation, costs at most the reservation of its key and `δ`, the invocation began having
spent at most the cap with `δ` for each task the queue may run at once, or nothing. -/
theorem Invocations.began_spent_le {cfg : PipelineConfig} {done : List (PipelineState × List Task × PipelineState)}
    {began : PipelineState} (chain : Invocations cfg done began) (c δ : Cost) (capped : cfg.maxRunSpend = some c)
    (overshoot : 0 ≤ δ) {more : List SpendRow} (pre : began.spendOf cfg <+: more) (within : ChargedWithin δ more 0) :
    began.runSpend.spent ≤ max 0 (c + δ * cfg.queue.most) := by
  induction chain with
  | first => exact Int.le_max_left _ _
  | @resumed _ began ids s taken env appending _ reached _ cut ih =>
    cases taken with
    | true => rw [taken_runSpend]; exact Int.le_max_left _ _
    | false =>
      have since := reached.spendSince δ
      have sPre : s.spendOf cfg <+: more := (resume_spend_prefix since.kept env appending).trans pre
      have beganLe := ih (since.grows.trans sPre)
      have committedLe := reached.committed_le_charged c δ capped overshoot ((within.prefix sPre).mono (Nat.zero_le _))
      have resumed := resume_spent_le since.kept env appending cut c δ capped overshoot pre (Nat.zero_le _) within
      have := Int.le_max_left 0 (c + δ * cfg.queue.most)
      have := Int.le_max_right 0 (c + δ * cfg.queue.most)
      have := Int.le_max_left began.runSpend.spent (c + δ * cfg.queue.most)
      have := Int.le_max_right began.runSpend.spent (c + δ * cfg.queue.most)
      have := Int.le_max_left (s.runSpend.committed δ) (c + δ * cfg.queue.most)
      have := Int.le_max_right (s.runSpend.committed δ) (c + δ * cfg.queue.most)
      rcases Int.le_total began.runSpend.spent (c + δ * cfg.queue.most) with a | a <;>
      rcases Int.le_total (s.runSpend.committed δ) (c + δ * cfg.queue.most) with b | b <;>
      rcases Int.le_total 0 (c + δ * cfg.queue.most) with d | d <;>
      simp only [Int.max_def] at * <;> split at * <;> unfold Cost at * <;> omega

/-- The run spend cap holds across every invocation of a run, but for one overshoot of each task
the queue may run at once. Under a cap `c`, when every `charged` row of the spend log costs at most
the reservation of its key and `δ`, everything the spend log of a state of any invocation charges,
with each reservation held and `δ` for each, is at most the cap with `δ` for each task the queue may
run at once, or nothing. What the log charges is the cost of every launch it shows settled, in
every invocation, and the reservation `r` of every launch whose settle the end of an invocation cut,
which the next resume counted; such a launch cost at most `r + δ`. So the settled launches, with
each cut launch at `r + δ`, cost at most the cap, `δ` for each task that may run at once, and `δ`
for each cut launch. -/
theorem Invocations.committed_le {cfg : PipelineConfig} {done : List (PipelineState × List Task × PipelineState)}
    {began : PipelineState} (chain : Invocations cfg done began) {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (c δ : Cost) (capped : cfg.maxRunSpend = some c) (overshoot : 0 ≤ δ)
    (truth : Nat → Cost) (spends : Spends δ truth (s.spendOf cfg) 0) :
    s.runSpend.committed δ ≤ max 0 (c + δ * cfg.queue.most) := by
  have since := h.spendSince δ
  have within := ChargedWithin.of_spends overshoot since.kept.settled spends
  have beganLe := chain.began_spent_le c δ capped overshoot since.grows within
  have committedLe := h.committed_le c δ capped overshoot truth (spends.mono (Nat.zero_le _))
  have := Int.le_max_left 0 (c + δ * cfg.queue.most)
  have := Int.le_max_right 0 (c + δ * cfg.queue.most)
  rcases Int.le_total began.runSpend.spent (c + δ * cfg.queue.most) with a | a <;>
  simp only [Int.max_def] at * <;> split at * <;> unfold Cost at * <;> omega

/-- Of a state of any invocation of a run: what the spend log charges, the settled launches of
every invocation at their costs and each launch a resume counted at its reservation, is at most
the cap with `δ` for each task the queue may run at once, or nothing. -/
theorem Invocations.spent_le {cfg : PipelineConfig} {done : List (PipelineState × List Task × PipelineState)}
    {began : PipelineState} (chain : Invocations cfg done began) {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (c δ : Cost) (capped : cfg.maxRunSpend = some c) (overshoot : 0 ≤ δ)
    (truth : Nat → Cost) (spends : Spends δ truth (s.spendOf cfg) 0) :
    spentOf (s.spendOf cfg) ≤ max 0 (c + δ * cfg.queue.most) := by
  have kept := (h.spendSince δ).kept
  rw [← kept.spent]
  exact Int.le_trans (RunSpend.spent_le_committed _ δ overshoot kept.nonneg)
    (chain.committed_le h c δ capped overshoot truth spends)

/-- Of a state of any invocation of a run under a cap: what every round settled in any invocation
truly cost together, when each cost what it reported, or reported no cost, and cost at most the
reservation of its key and `δ` (`Spends`), is at most the cap with `δ` for each task the queue may
run at once, and `δ` for each round whose cost was not known (`unknownOf`): a round that reported
its cost is counted at it, and a round whose cost was not known, as one the end of an invocation
cut, at its reservation, which it passed by `δ` at most. -/
theorem Invocations.truthSpent_le {cfg : PipelineConfig} {done : List (PipelineState × List Task × PipelineState)}
    {began : PipelineState} (chain : Invocations cfg done began) {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (c δ : Cost) (capped : cfg.maxRunSpend = some c) (overshoot : 0 ≤ δ)
    (truth : Nat → Cost) (spends : Spends δ truth (s.spendOf cfg) 0) :
    truthOf truth (s.spendOf cfg) ≤ max 0 (c + δ * cfg.queue.most) + δ * unknownOf (s.spendOf cfg) := by
  have settled := (h.spendSince δ).kept.settled
  rw [capped] at settled
  have := truthOf_le δ truth _ settled spends
  have := chain.spent_le h c δ capped overshoot truth spends
  unfold Cost at *; omega

/-! ## A run that spent its cap -/

/-- Once the run spent its cap, the queue defers every task as it would start it, with the cause
`run_spend`, before it asks the runner. -/
theorem queueEnv_spentOut (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState)
    (spent : s.runSpend.spentOut = true) (task : Task) :
    (s.queueEnv cfg env).deferral task = some { cause := runSpendCause } := by
  simp [queueEnv, spent]

/-- While the run has not spent its cap, the queue asks the runner whether to defer a task. -/
theorem queueEnv_unspent (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState)
    (unspent : s.runSpend.spentOut = false) (task : Task) :
    (s.queueEnv cfg env).deferral task = env.queue.deferral task := by
  simp [queueEnv, unspent]

/-- Once the run spent its cap, a pass begins no attempt: the tasks that run are those that ran, then
tasks whose attempt goes on, whose runner checks the cap before each round (`reserve_spentOut`). -/
theorem pass_spentOut_running (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState)
    (spent : s.runSpend.spentOut = true) : ∃ more : List QueueEntry,
      (Contraagent.pass cfg.queue (s.queueEnv cfg env) env.now s.queue).running = s.queue.running ++ more
        ∧ ∀ r ∈ more, r.question.isSome = true :=
  pass_deferred_running _ _ _ _ fun task => by rw [queueEnv_spentOut cfg env s spent task]; rfl

/-- Once the run spent its cap, a reservation is granted nothing and changes nothing. -/
theorem reserve_spentOut (cfg : PipelineConfig) (s : PipelineState) (key : Key) (need : Option Cost)
    (spent : s.runSpend.spentOut = true) : s.reserve cfg key need = s := by
  have is := RunSpend.reserve_spentOut s.runSpend key need spent
  unfold PipelineState.reserve Log.changeRows
  rw [is]
  simp only [reservedRows, List.append_nil, List.drop_length, List.map_nil]
  simp [Log.append]

/-- A pass writes no journal row: a task it defers, with the cause `run_spend` or any other, adds
no row to the journal. -/
theorem pass_journal (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) :
    (s.withQueue cfg env (Contraagent.pass cfg.queue (s.queueEnv cfg env) env.now s.queue)).journal = s.journal := by
  obtain ⟨added, log, quiet⟩ := (QueueState.Arrived.pass cfg.queue (s.queueEnv cfg env) env.now s.queue).quiet
  unfold PipelineState.withQueue
  rw [addedEvents_of log]
  exact handleAll_journal cfg env _ _ fun event mem => quiet event (List.mem_reverse.mp mem)

/-- The end of a task with a deferred outcome writes no journal row: an attempt the run spend cap
deferred before its first launch, as one whose every hop rests, adds no row to the journal. -/
theorem done_deferred_journal (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (id : String)
    (outcome : Outcome) (waitS : Duration) (deferred : outcome.stop = Stop.deferred) :
    (s.withQueue cfg env (Contraagent.done cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS)).journal
      = s.journal := by
  cases found : s.queue.running.find? (·.task.id == id) with
  | none =>
    rw [QueueState.done_none _ _ _ _ _ _ _ found]
    unfold PipelineState.withQueue
    rw [addedEvents_of (rest := []) (by rfl)]
    rfl
  | some e =>
    obtain ⟨added, log, quiet⟩ :=
      (QueueState.Arrived.done_deferred cfg.queue (s.queueEnv cfg env) env.now s.queue id outcome waitS found deferred).quiet
    unfold PipelineState.withQueue
    rw [addedEvents_of log]
    exact handleAll_journal cfg env _ _ fun event mem => quiet event (List.mem_reverse.mp mem)


end PipelineState

/-- info: 'Contraagent.PipelineState.Reachable.spend_rows' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.spend_rows

/-- info: 'Contraagent.PipelineState.Reachable.runSpent_le' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.runSpent_le

/-- info: 'Contraagent.PipelineState.Invocations.committed_le' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Invocations.committed_le

/-- info: 'Contraagent.PipelineState.Invocations.truthSpent_le' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Invocations.truthSpent_le


/-- info: 'Contraagent.PipelineState.pass_journal' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.pass_journal

end Contraagent
