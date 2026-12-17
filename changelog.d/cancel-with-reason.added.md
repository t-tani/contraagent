Flow code cancels a task with a reason: `pending.cancel(reason)`. The run records the cancel in
a new log, `cancels.jsonl` (`cancels.schema.json`), on disk before it stops the task, and flow
code that awaits the task gets `TaskFailed` with the stop `cancelled` and `result.reason`, and
`Pending.output` raises `ValueError`, even when the task's attempt ended ok as the cancel came; the progress line of the task's end then says `cancelled` too, and names how the attempt ended. A resume does not start a cancelled task
again and gives the same cancel, also of a task that still ran as the run ended. The cancel of a task called with `.options(cancellable=True)`
that no flow call waits for any more is recorded the same way, with the reason `unawaited`, so
a resume no longer runs such a task again: it gives the rows the task emitted before its cancel,
then the cancel, so an `Arrivals` follows its record. What the end of a run stops is no cancel. The journal row of an attempt that ended `cancelled` holds the cancel's reason (`reason`). The monitor shows a cancelled task with its reason (`PlanNode.cancelled`),
and its state follows the cancels log. `lean/Contraagent/Pipeline/Pipeline/Cancels.lean`, `Reasons.lean`
and `Unstarted.lean` prove what a run promises of a cancel. `FlowDriver` has `cancel(key, reason)`.
