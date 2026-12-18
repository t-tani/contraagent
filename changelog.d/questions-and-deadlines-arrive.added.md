Questions and deadlines are items of `contraagent.arrivals`. A task's `Pending` gives its
questions (`Ask`) among its rows, in the order the task sent them, before its result, and while
an open `Arrivals` has the task as a source the run does not answer its questions `no_reader`.
`contraagent.deadline(seconds)` returns a `Deadline`, whose one item arrives once the wall clock
passes its time; the run writes its time to a new log, `deadlines.jsonl` (`deadlines.schema.json`),
before flow code gets it, a write that fails raises and makes no deadline, and a flow call that
waits for a deadline is not closed as stuck. The arrivals log records a question with its life and
a deadline with `{"deadline": n}`, and a resume gives both in the recorded order: a deadline made
again takes its recorded time, arrives at its recorded place while the `Arrivals` follows its
record, and once that time passed after it. `contraagent.deadline()`, with no seconds, is the
run's own deadline as such a source: it arrives once the run's deadline in the invocation passed,
at its recorded place while the `Arrivals` follows its record, and the run writes no row of its
time; in a run with no deadline it raises `RuntimeError` (`run_deadline_item`).
`lean/Contraagent/Dispatch/Flow/Deadlines.lean` and `Pipeline/Pipeline/Deadlines.lean` prove what
a run promises of them.
