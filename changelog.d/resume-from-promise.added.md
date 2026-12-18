The Lean specification describes a run that resumes from another: a resume begins an invocation
of the same run or of a new run that resumes from it, so every promise holds on a chain of runs
of any length. The promise `taken_over` says which records the new run takes over, and
`taken_result_final` that a result the earlier run recorded is final in the new run.
`ObservedRun.cancel_kept` and `ObservedRun.cancel_lifted` say that a kept cancel holds in every
later invocation, and one that its flow call made after it had received a result that a resume
redoes in none, in a resume and in a run that resumes from another alike.
