import Contraagent

open Contraagent

/-- Of a task whose cancel the run held as the invocation began, every result flow code gets is the
cancel, and once flow code gets one, no process of the task runs on the run's own host. It takes a
run up to some point as flow code observed it (`ObservedRun`) and two named assumptions: the ids of each
invocation do not collide (`ObservedRun.Apart`), and a launch on the run's own host stops its process
group before the runner returns (`LocalGroupStops`). -/
theorem recorded_cancel_stops {cfg : PipelineConfig} (run : ObservedRun cfg) (apart : run.Apart)
    {here : Key → Nat} (stops : LocalGroupStops run.now here) {key : Key} {reason : String}
    (recorded : run.cancelledAtStart key reason) {r : FlowResult} (gets : run.gets key r) :
    r.reason = some reason ∧ here key = 0 :=
  ⟨(run.cancel_final apart recorded).2.2 r gets, (run.cancel_stopped apart stops gets).2⟩

/-- Every result flow code was given (a `give` run step) was, at an earlier point of the run, the result
of a key whose cancel, when the run held one there, it carries. -/
theorem given_carries_cancel {cfg : PipelineConfig} (run : ObservedRun cfg) (apart : run.Apart) {key : Key}
    {r : FlowResult} (given : run.delivered key r) :
    ∃ earlier : ObservedRun cfg, earlier.Later run
      ∧ ∀ reason, earlier.cancelReason key = some reason → r.reason = some reason :=
  let ⟨earlier, later, gets, _⟩ := run.delivered_gets given
  ⟨earlier, later, fun _ held => earlier.cancel_wins (later.apart apart) held gets⟩

/-- A task that flow code cancelled, with a cancel that is kept (`RunStep.cancel key reason true true`),
starts no attempt in any later invocation, of the run or of a run that resumes from it: the cancel is in
force as each such invocation begins, so no `started` run step of its key comes in it. -/
theorem cancelled_task_stays_stopped {cfg : PipelineConfig} {earlier run : ObservedRun cfg}
    (after : earlier.Later run) (resumed : run.done ≠ earlier.done) (apart : run.Apart) {key : Key}
    {reason : String} (kept : RunStep.cancel key reason true true ∈ earlier.steps) : ¬ run.started key :=
  let ⟨_, _, _, atStart⟩ := earlier.cancel_kept after kept
  (run.cancel_final apart (atStart resumed)).2.1

/-- A result flow code was given in the current invocation, other than a skip or a deferral, came from
an attempt that finished in that invocation with the same stop: the `finished` run step of an attempt
of its key comes before the `give`. -/
theorem given_after_finish {cfg : PipelineConfig} (run : ObservedRun cfg) (apart : run.Apart) {key : Key}
    {r : FlowResult} (given : RunStep.give key none none (some r) ∈ run.current)
    (notSkipped : r.stop ≠ Stop.skipped) (notDeferred : r.stop ≠ Stop.deferred) : run.ended key r.stop :=
  let ⟨_, _, split⟩ := List.append_of_mem given
  let ⟨attempt, ok, first⟩ := run.finished_before_give apart split notSkipped notDeferred
  ⟨attempt, ok, split ▸ List.mem_append_left _ first⟩

/-- info: 'recorded_cancel_stops' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms recorded_cancel_stops

/-- info: 'given_carries_cancel' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms given_carries_cancel

/-- info: 'cancelled_task_stays_stopped' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms cancelled_task_stays_stopped

/-- info: 'given_after_finish' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms given_after_finish
