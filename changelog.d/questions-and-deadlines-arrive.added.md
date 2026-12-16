Questions and deadlines are sources of `contraagent.arrivals`. An `Asks` (`pending.asks()`)
gives each question its task asks as an item, in the order asked, and while an open `Arrivals`
reads the questions the run does not answer them `no_reader`. `contraagent.deadline(seconds)`
returns a `Deadline`, whose one item arrives once the wall clock passes its time; the run
writes its time to a new log, `deadlines.jsonl` (`deadlines.schema.json`), before flow code gets
it, a write that fails raises and makes no deadline, and a flow call that waits for a deadline is
not closed as stuck. The arrivals log records a question with its life and a deadline with
`{"deadline": n}` (`ArrivalItem.ask`, `ArrivalItem.deadline`, `DeadlineMark`), and a resume
gives both in the recorded order: a deadline made again takes its recorded time, arrives at its
recorded place while the `Arrivals` follows its record, and once that time passed after it.
`FlowDriver` takes `deadlines`, `on_deadline` (`OnDeadline`) and `clock`.
`lean/Contraagent/Dispatch/Flow/Deadlines.lean` and `Pipeline/Pipeline/Deadlines.lean` prove what
a run promises of them.
