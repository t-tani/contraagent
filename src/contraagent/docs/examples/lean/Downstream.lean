import Contraagent

open Contraagent PipelineState

/-- Of a task whose cancel the run recorded before the invocation began, every result flow code
gets is the cancel, and once flow code holds one, no process of the task runs on the run's own
host. It takes a state an invocation reaches (`Reachable`) and two named assumptions: the ids of
the invocation do not collide (`IdsApart`), and a launch on the run's own host stops its process
group before the runner returns (`LocalGroupStops`). -/
theorem recorded_cancel_stops {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : IdsApart ids) {here : Key → Nat}
    (stops : LocalGroupStops s here) {key : Key} {reason : String}
    (recorded : began.cancelOf cfg key = some reason) {r : FlowResult}
    (held : r ∈ s.driver.resultsOf key) : r.reason = some reason ∧ here key = 0 :=
  ⟨(Promises.cancel_final h apart recorded).2.2.2 r held, (Promises.cancel_stopped h apart held stops).2.2⟩

/-- info: 'recorded_cancel_stops' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms recorded_cancel_stops
