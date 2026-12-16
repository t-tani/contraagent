A run that resumes from another (`resume_from`) stops the agents that the other run left
running, and waits out a launch on a worker whose connection the other run lost, before it
starts a task, as a resume of the other run does.
