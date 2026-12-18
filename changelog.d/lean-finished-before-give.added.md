The Lean package proves that the `finished` run step of the attempt whose result flow code gets
comes before the `give` of that result, in the same invocation, but for a result `skipped` or
`deferred`, which has no `finished` (`ObservedRun.finished_before_give`). It rests on two new
invariants of a run: every result the flow driver holds is one the queue finished, with its key and
its stop, and every `result` event of the queue has its `finished` step.
