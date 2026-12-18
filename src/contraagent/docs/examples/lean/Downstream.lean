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

/-- Every result flow code was given (a `give` run step) was, at an earlier point of the run whose
steps are the first of the run's, the result of a key whose cancel, when the run held one there, it
carries. -/
theorem given_carries_cancel {cfg : PipelineConfig} (run : ObservedRun cfg) (apart : run.Apart) {key : Key}
    {r : FlowResult} (given : run.delivered key r) :
    ∃ earlier : ObservedRun cfg, earlier.steps <+: run.steps
      ∧ ∀ reason, earlier.cancelReason key = some reason → r.reason = some reason :=
  let ⟨earlier, first, apartThen, gets⟩ := run.delivered_gets given
  ⟨earlier, first, fun _ held => earlier.cancel_wins (apartThen apart) held gets⟩

/-- info: 'recorded_cancel_stops' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms recorded_cancel_stops

/-- info: 'given_carries_cancel' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms given_carries_cancel
