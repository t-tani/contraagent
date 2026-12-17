A run that resumes from another (`resume_from`) now copies that run's journal rows into a file
of its own, `resumed_from.jsonl`, and the in-flight markers of the tasks that run's end cut. A
resume of the new run, and a run that resumes from it, read those rows before the new run's
journal. They skip what the earlier run finished also when the new run did not reach the task,
or ended before it did, and run again a task whose attempt an end cut. Before, a run that
resumed from a run that resumed from another ran such a task again, and so did a resume of a
run that ended before it reached a task it would have taken over. `contraagent docs
compatibility` lists, in a table, each record a run that resumes from another takes over: all
but the spend, which starts from nothing in each run.
