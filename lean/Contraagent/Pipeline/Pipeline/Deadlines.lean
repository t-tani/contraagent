import Contraagent.Pipeline.Pipeline.Arrivals
import Contraagent.Dispatch.Flow.Deadlines

/-!
# A time box's deadline is on disk before the box exists, and a resume keeps it as `deadline_from` says

Flow code enters a time box in a flow call (`PipelineState.deadline`, `async with
contraagent.time_box(seconds)`). When the rows of the deadlines that a resume read hold the deadline of
that flow call's box of that number, the box takes that deadline, and the run writes nothing
(`deadline_recorded`): a box entered again in a resume passes when it passed in the invocation that
entered it first, at once when that time is past. Else its deadline is the clock's reading and the
seconds, and the run appends its row to the deadlines log, every byte of it, in the call that enters
the box, before flow code gets it (`Reachable.deadline_written`; the log's last line is ended in every
state a run reaches, `ArrivalsKept.deadlinesEnded`); when that append fails (a full disk), the run
makes no box, nothing changes, and flow code's block raises (`deadline_fails`). Either way the deadline
is no later than the deadline of the box the code is in (`capped`). A resume reads those rows once, as
it reads the arrivals log, and only when `deadline_from` is `run` or `chain`; a run that resumes from
another takes that run's rows only when it is `chain` (`resume_deadlines`).

A deadline is given to the flow code only by the clock step, at a reading at or past its time, or by
the records of the `Arrivals` that name it at their place with its mark, without the clock
(`clock_gives`, `dueRecorded_gives`); in every state a run reaches, each deadline given in the
invocation was given once, and by a reading of the clock at or past its time or by a record that the
arrivals log held as the invocation began (`Reachable.deadlines_due`, from the driver's
`Reachable.dueHolds`). In the step that gives it, each `Arrivals` that waits with it as a
source is woken (`clock_wakes`). The item of a deadline an `Arrivals` gives while it does not follow
its record is in the arrivals log before flow code reads it, as every such item is
(`Reachable.record_taken`); one it gives from its record needs no row, and a resume that follows the
record gives it at the same place (`Reachable.follows`, `FlowDriverState.oracle_determines`).

A flow call that waits for a deadline the clock is still to give is not closed as stuck
(`FlowDriverState.closeStuck_pending`), and the run does not answer the questions of waiting tasks
with no value meanwhile (`FlowDriverState.waitsForTasks`): the clock step will wake it.
-/

namespace Contraagent

namespace PipelineState

/-- When the rows read as the invocation began hold the deadline of the next box of the flow call, the
box takes that deadline, no later than the box it is in, and the run writes no row of it: the driver
records none. -/
theorem deadline_recorded (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) {call : FlowCallPath}
    {found : FlowCall} (is : s.driver.callOf call = some found) (seconds : Duration) (within : Option Time) {time : Time}
    (recorded : deadlineOf s.deadlineRecords call.id found.deadlines = some time) :
    s.deadline cfg env call (some seconds) within = s.drive cfg env (s.driver.deadline call (capped within time) false).1
      ∧ (s.driver.deadline call (capped within time) false).1.deadlineRows = s.driver.deadlineRows
      ∧ (s.driver.deadline call (capped within time) false).1.deadlines
          = s.driver.deadlines ++ [{ call := call, number := found.deadlines, time := capped within time }] := by
  refine ⟨?_, ?_, ?_⟩
  · unfold PipelineState.deadline
    rw [is]
    dsimp only
    rw [recorded]
  · unfold FlowDriverState.deadline
    rw [is]
    rfl
  · unfold FlowDriverState.deadline
    rw [is]

/-- When no row read holds its time and the append of its row fails, the run makes no deadline:
nothing changes, and flow code's call raises. -/
theorem deadline_fails (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) {call : FlowCallPath}
    {found : FlowCall} (is : s.driver.callOf call = some found) (seconds : Duration) (within : Option Time)
    (unrecorded : deadlineOf s.deadlineRecords call.id found.deadlines = none) (fails : env.deadlineFails = true) :
    s.deadline cfg env call (some seconds) within = s := by
  unfold PipelineState.deadline
  rw [is]
  dsimp only
  rw [unrecorded]
  simp [fails]

/-- When no row read holds its deadline and the append of its row does not fail, the box's deadline is
the seconds after the clock's reading, no later than the box it is in, and the run appends its row to
the rows of the deadlines, every byte of it, in the call that enters it: the driver records the row,
and the run's record of the call (`withDriver`) holds it after the rows before. -/
theorem Reachable.deadline_written {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (env : PipelineEnv) {call : FlowCallPath}
    {found : FlowCall} (is : s.driver.callOf call = some found) (seconds : Duration) (within : Option Time)
    (unrecorded : deadlineOf s.deadlineRecords call.id found.deadlines = none) (written : env.deadlineFails = false) :
    s.deadline cfg env call (some seconds) within = s.drive cfg env (s.driver.deadline call (capped within (env.now + seconds)) true).1
      ∧ (s.withDriver cfg env (s.driver.deadline call (capped within (env.now + seconds)) true).1).deadlines.rows cfg.deadlineFormat
          = s.deadlines.rows cfg.deadlineFormat
            ++ [{ call := call.id, number := found.deadlines, time := capped within (env.now + seconds) }]
      ∧ (s.driver.deadline call (capped within (env.now + seconds)) true).1.deadlines
          = s.driver.deadlines ++ [{ call := call, number := found.deadlines, time := capped within (env.now + seconds) }] := by
  have driverIs : (s.driver.deadline call (capped within (env.now + seconds)) true).1.deadlineRows
      = { call := call.id, number := found.deadlines, time := capped within (env.now + seconds) } :: s.driver.deadlineRows := by
    unfold FlowDriverState.deadline
    rw [is]
    rfl
  refine ⟨?_, ?_, ?_⟩
  · unfold PipelineState.deadline
    rw [is]
    dsimp only
    rw [unrecorded]
    simp [written]
  · show (s.deadlines.changeRows cfg.deadlineFormat fun rows => rows ++ _).rows cfg.deadlineFormat = _
    rw [driverIs]
    have one : ({ call := call.id, number := found.deadlines, time := capped within (env.now + seconds) } :: s.driver.deadlineRows).take
        (({ call := call.id, number := found.deadlines, time := capped within (env.now + seconds) } :: s.driver.deadlineRows).length
          - s.driver.deadlineRows.length) = [{ call := call.id, number := found.deadlines, time := capped within (env.now + seconds) }] := by
      simp
    rw [one, List.reverse_singleton]
    exact Log.changeRows_rows cfg.deadlineFormat s.deadlines h.arrivalsKept.deadlinesEnded _ (List.prefix_append _ _)
  · unfold FlowDriverState.deadline
    rw [is]

/-- The run's box (`contraagent.time_box()` at the top level, no seconds): in a run with a deadline,
flow code's call makes the next box of the flow call, whose deadline is the run's deadline in the
invocation, whatever the rows of the deadlines read as the invocation began hold, and the run writes
no row of it: a resume makes it again at the run's deadline of its own invocation. -/
theorem runDeadline_made (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) {call : FlowCallPath}
    {found : FlowCall} (is : s.driver.callOf call = some found) (within : Option Time) {time : Time}
    (has : cfg.runDeadline = some time) :
    s.deadline cfg env call none within = s.drive cfg env (s.driver.deadline call time false).1
      ∧ (s.driver.deadline call time false).1.deadlineRows = s.driver.deadlineRows
      ∧ (s.driver.deadline call time false).1.deadlines
          = s.driver.deadlines ++ [{ call := call, number := found.deadlines, time := time }] := by
  refine ⟨?_, ?_, ?_⟩
  · unfold PipelineState.deadline
    rw [is]
    dsimp only
    rw [has]
  · unfold FlowDriverState.deadline
    rw [is]
    rfl
  · unfold FlowDriverState.deadline
    rw [is]

/-- In a run with no deadline, flow code's call for the run's box makes none: nothing changes, and
the box it gets has no deadline. -/
theorem runDeadline_none (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (call : FlowCallPath)
    (within : Option Time) (none_ : cfg.runDeadline = none) : s.deadline cfg env call none within = s := by
  unfold PipelineState.deadline
  split
  · rfl
  · dsimp only
    rw [none_]

/-- A resume reads the rows of the deadlines once, after it ended a last line cut short, and gives each
box its flow code enters again the deadline they hold, as `deadline_from` chooses: on each invocation
(`invocation`) it reads none, and every box counts anew; on the run's first invocation (`run`) it reads
the run's own rows, and a run that resumes from another begins with an empty log, taking none of that
run's; on the chain's (`chain`) it reads them, the earlier run's too. -/
theorem resume_deadlines (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (appending : Option TaskResult)
    {taken : Bool} :
    (cfg.deadlineFrom = .invocation → (s.resume cfg env appending taken).deadlineRecords = [])
      ∧ (cfg.deadlineFrom = .run → (s.resume cfg env appending taken).deadlineRecords
          = if taken then [] else s.deadlines.endLine.rows cfg.deadlineFormat)
      ∧ (cfg.deadlineFrom = .chain → (s.resume cfg env appending taken).deadlines = s.deadlines.endLine
          ∧ (s.resume cfg env appending taken).deadlineRecords = s.deadlines.endLine.rows cfg.deadlineFormat) := by
  refine ⟨fun is => ?_, fun is => ?_, fun is => ?_⟩
  · show s.deadlinesRead cfg taken = []
    simp [deadlinesRead, is]
  · show s.deadlinesRead cfg taken = _
    cases taken <;> simp [deadlinesRead, deadlinesKept, is] <;> rfl
  · refine ⟨?_, ?_⟩
    · show s.deadlinesKept cfg taken = _
      simp [deadlinesKept, is]
    · show s.deadlinesRead cfg taken = _
      simp [deadlinesRead, deadlinesKept, is]

/-- The clock step at the reading `env.now` gives the flow code each deadline whose time passed by then
and that was not given, and no other deadline. -/
theorem clock_gives (env : PipelineEnv) (s : PipelineState) :
    ∀ d ∈ s.driver.passedAt env.now, d.time ≤ env.now ∧ d ∈ s.driver.deadlines ∧ d.item ∉ s.driver.gave :=
  FlowDriverState.tick_passed s.driver env.now

/-- In the clock step that gives a deadline, each `Arrivals` that waited with it as a source no longer
waits: its flow code asks it again, and gets the deadline. -/
theorem clock_wakes (env : PipelineEnv) (s : PipelineState) {d : Deadline}
    (held : d ∈ s.driver.deadlines) (passed : d.time ≤ env.now) (fresh : d.item ∉ s.driver.gave) :
    d.item ∈ (s.driver.tick env.now).gave
      ∧ ∀ b ∈ (s.driver.tick env.now).arrivalsMade, b.waiting = true → d.source ∉ b.sources :=
  ⟨FlowDriverState.tick_given s.driver env.now held passed, FlowDriverState.tick_wakes s.driver env.now held passed fresh⟩

/-- The give of the deadlines the records name reads no clock, and gives only a deadline that an open
`Arrivals` that follows its record names at its place, with the deadline's mark. -/
theorem dueRecorded_gives (s : PipelineState) :
    ∀ d ∈ s.driver.recalled, ∃ a ∈ s.driver.arrivalsMade, a.follows = true
      ∧ a.oracle[a.taken.length]? = some d.item ∧ a.markAt = some (.deadline d.number) := by
  intro d mem
  obtain ⟨_, _, a, aMem, _, follows, at_, marked, _⟩ := (FlowDriverState.dueRecorded_named s.driver).2.2 d mem
  exact ⟨a, aMem, follows, at_, marked⟩

/-- In every state a run reaches, each deadline the driver gave the flow code in the invocation was
given once, and either by a reading of the clock the run made at or past its time, or, with no
reading, by the record of an `Arrivals`: the arrivals log as the invocation began names it, at a
place of the record of a flow call and a number, with its mark. No deadline arrives before its time
unless the record says so. -/
theorem Reachable.deadlines_due {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) :
    (s.driver.gave.filter (·.deadline.isSome)).Nodup
      ∧ ∀ item ∈ s.driver.gave, item.deadline.isSome = true →
        ∃ e ∈ s.driver.dueGiven, e.1.item = item
          ∧ ((∃ now, e.2 = some now ∧ e.1.time ≤ now)
            ∨ (e.2 = none ∧ ∃ (call : FlowCallId) (number k : Nat),
                (recordOf (began.arrivals.rows cfg.arrivalsFormat) call number)[k]? = some item
                ∧ ((marksOf (began.arrivals.rows cfg.arrivalsFormat) call number)[k]?).join
                  = some (ArrivalMark.deadline e.1.number))) := by
  have d := h.components.driver.dueHolds
  have kept := h.arrivalsKept
  obtain ⟨records, read⟩ := h.records_began
  refine ⟨by rw [d.given]; exact d.once, fun item mem timed => ?_⟩
  have inFilter : item ∈ s.driver.gave.filter (·.deadline.isSome) := List.mem_filter.mpr ⟨mem, timed⟩
  rw [d.given] at inFilter
  obtain ⟨e, eMem, rfl⟩ := List.mem_map.mp inFilter
  refine ⟨e, eMem, rfl, ?_⟩
  cases reading : e.2 with
  | some now => exact .inl ⟨now, rfl, d.passed e eMem now reading⟩
  | none =>
    obtain ⟨a, held, k, at_, marked⟩ := d.named e eMem reading
    refine .inr ⟨rfl, a.call.id, a.number, k, ?_, ?_⟩
    · rw [← read, ← records, ← kept.oracles a held]; exact at_
    · rw [← read, ← records, ← kept.marks a held]; exact marked

end PipelineState

/-- info: 'Contraagent.PipelineState.Reachable.deadlines_due' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.deadlines_due

/-- info: 'Contraagent.PipelineState.Reachable.deadline_written' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.deadline_written

/-- info: 'Contraagent.PipelineState.clock_wakes' depends on axioms: [propext, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.clock_wakes

end Contraagent
