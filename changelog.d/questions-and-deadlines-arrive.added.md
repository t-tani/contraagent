Questions and time boxes are items of `contraagent.arrivals`. A task's `Pending` gives its
questions (`Ask`) among its rows, in the order the task sent them, before its result, and while
an open `Arrivals` has the task as a source the run does not answer its questions `no_reader`. A
`TimeBox` gives one item, once its deadline passed; the run writes the deadline of each box flow
code enters to a new log, `deadlines.jsonl` (`deadlines.schema.json`), before the box exists, a
write that fails raises and makes no box, and a flow call that waits for a box is not closed as
stuck. The arrivals log records a question with its life and a box with `{"deadline": n}`, its
number among the boxes of its flow call, and a resume gives both in the recorded order: a box
arrives at its recorded place while the `Arrivals` follows its record, and once its deadline
passed after it. `contraagent.time_box()` at the top level gives the run's box, which arrives once
the run's deadline in the invocation passed; in a run with no deadline it has none, and an
`Arrivals` passes over it.
`lean/Contraagent/Dispatch/Flow/Deadlines.lean` and `Pipeline/Pipeline/Deadlines.lean` prove what
a run promises of them.
