"""Coding agents for tests, and what notes the steps of a run: `contraagent.testing` publishes
them, and its module docstring is the reference.

* `stub`     `StubAgent`: a coding agent that plays scripted replies in the run's own process
* `process`  `ProcessAgent`: one that runs as a process group of its own, on a real launch path;
             `program` is the program it runs as
* `steps`    `RunSteps`: the steps of a run that flow code observes, as the code makes them
             (`dispatch.steps`), each a row with what readers of the run's files read after it
"""
