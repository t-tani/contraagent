The Lean specification describes a run that resumes from another: a resume begins an invocation
of the same run or of a new run that resumes from it, so every promise holds on a chain of runs
of any length. The promise `taken_over` says which records the new run takes over, and
`taken_result_final` that a result the earlier run recorded is final in the new run.
`cancel_flow_kept` and `cancel_redone_lifted` say that a cancel of flow code's holds in every
later invocation, and one that a result a resume redoes led to in none, in a resume and in a run
that resumes from another alike; `cancel_cause` that a cancel's row names the cause it was made
of; and `once_one_task` that a task call with `once` creates the task of its key once.
