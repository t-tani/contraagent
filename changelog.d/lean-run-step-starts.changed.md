The Lean `RunStep.start` and `RunStep.resume` hold the run's starts (`RunStarts`), as the code's
`start` and `resume` rows hold `first_started_at` and `chain_started_at`, and
`ObservedRun.deadline_counts_from` states where the run's deadline counts from in the words of the
run steps: the chain start the first `start` names, the current run's first start
(`RunStep.runStart`), or the current invocation's own start (`ObservedRun.starts`). An `ObservedRun`
now begins with a `start` at some time, and a resume takes the clock's reading.
