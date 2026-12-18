A time box is a block of flow code: `async with contraagent.time_box(seconds) as box:` fixes the
box's deadline as the block enters it, an instant by the wall clock, and holds the tasks created in
the block, and in the flow calls it starts, to it; the deadline is never later than that of the box
the code is in, and the run's deadline is the outermost box. `contraagent.time_box()`, with no
seconds, gives the box the code is in, at the top level the run's. A box is a source of an
`Arrivals`. Renamed: `await time_box(coroutine, deadline_s=, ...)` → `async with
contraagent.time_box(seconds, ...)`; `TimeBox.flow_call` → `TimeBox.name` (`<flow call>#<number>`),
and a `TimeBox` is no longer built by hand; `DeferralCause.flow_call` → `DeferralCause.time_box`
(`deferred.jsonl` `cause.time_box`); `FlowCall.time_box` → `FlowCall.time_boxes`;
`FlowDriver.time_boxes(call)` is gone; `flow_calls.jsonl` records each box a flow call entered as
a row of event `time_box`, and the monitor's `FlowCallNode.time_box` → `FlowCallNode.time_boxes`.
The Lean `RunStep.deadline` holds the deadline of the box the code is in, and
`ObservedRun.box_deadline_step` replaces `ObservedRun.run_deadline_step` and
`PipelineState.Promises.run_deadline_item`; `TimeBox.flowCall` → `TimeBox.name` and
`DeferralCause.flowCall` → `DeferralCause.timeBox`.
