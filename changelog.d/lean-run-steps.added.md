The Lean package speaks of a run as flow code observes it, so that another Lake project states
its theorems without naming the state of the description. `RunStep` is a run step under the
names `contraagent.testing.RunSteps` notes, the start and the finish of an attempt and a
checkpoint of a Python task included, and `ObservedRun` is a run up to some point with the run steps it made, read
through predicates: the start and the finish of an attempt, a task a resume skipped, the results
flow code is given and gets, the tasks that run, the cancels the run holds, an end other than the
flow's, a resume, and a later point of the same run (`ObservedRun.Later`). The promises of a
finished result, of one live attempt of a key and of cancels are stated in these words too
(`ObservedRun.result_final`, `ObservedRun.one_live_attempt`, `ObservedRun.cancel_wins`,
`ObservedRun.cancel_stopped`, `ObservedRun.cancel_final`), with more: within one invocation, once
flow code got a result of a key it gets no other (`ObservedRun.result_once`), a `cancel` run step
that holds and is kept holds at every later point and in every later invocation
(`ObservedRun.cancel_kept`), one that is not kept, as one that its flow call made after it had
received a result that a resume redoes, is in force no more as the next invocation begins
(`ObservedRun.cancel_lifted`),
a time box's deadline is no later than that of the box it is in, and the run's box has the run's
deadline (`ObservedRun.box_deadline_step`), and
every start of an attempt comes after the task call of its task (`ObservedRun.called_before_started`).
`contraagent docs compatibility` lists the new names.
