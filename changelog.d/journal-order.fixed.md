The journal row of the result an agent task's runner returns is written as the queue ends the
task, as a Python task's is, so the journal holds the rows in the order the queue ended the tasks,
the order in which the flow was given their results, and a resume gives the results of the tasks
it skips in that order too. The runner's thread wrote it as the attempt ended, and a resume could
give them in another order. `RetryingRunner(on_attempt=)` now gets the result of each attempt that
a fresh attempt follows; the result `run` returns is its caller's to record (`Run.queue` journals it).
