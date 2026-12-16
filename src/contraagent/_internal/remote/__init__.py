"""Coding agents run by a worker on another host or in a container, the queue, the checks and the
records staying in the run's process (`contraagent docs workers`).

The decisions, each of which decides and does nothing else (`lean/Contraagent/Remote/` describes
the four):

* `connection.py`  `Connection`: the launches sent to one worker, which frame ends which, the
                   deadline on the run's own clock, and when the connection is cut
* `mirror.py`      `Mirror`: which changes of a worker's copy of a working directory are written back
* `worker.py`      `WorkerFile`: a worker's decisions over its run's file of records on its host
* `confine.py`     a kind's confinement: the files the run sends, the plan a worker builds for a
                   launch, its egress's answers, the canary's verdict, and what the check, the
                   run's start and the worker refuse

What does what they decide:

* `frames.py`      the frames on the worker's stdin and stdout, and the JSON of a launch and its result
* `serve.py`       `contraagent worker`: the worker, on its host
* `client.py`      `WorkerClient`: the run's side of one worker, its process and its connection
* `backend.py`     `RemoteBackend`: a coding agent whose launches a worker runs, in a copy of their own
* `workers.py`     `Workers`: a run's workers by name, each started at its first launch, or at the
                   run's start when a kind with a confinement names it
* `refusals.py`    what the check and the run's start refuse of the kinds' confinements, in words
* `confined.py`    a confined launch on its worker: its plan's input, its egress, its processes
                   started under the plan, and its record
* `bwrap.py`       bubblewrap's arguments for a plan, and what of its host a plan shows
* `egress.py`      a confined launch's egress: the HTTP proxy on its Unix socket
* `canary.py`      the canary a worker runs before its hello
* `enter.py`       the program bubblewrap runs first inside: Landlock, seccomp, the relay to the
                   egress and the checks, then the coding agent (the standard library alone)
* `probes.py`      the canary's program inside (the standard library alone)
"""
