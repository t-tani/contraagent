"""Coding agents run by a worker on another host or in a container, the queue, the checks and the
records staying in the run's process (`contraagent docs workers`).

The decisions, each of which decides and does nothing else (`lean/Contraagent/Remote/` describes
the three):

* `connection.py`  `Connection`: the launches sent to one worker, which frame ends which, the
                   deadline on the run's own clock, and when the connection is cut
* `mirror.py`      `Mirror`: which changes of a worker's copy of a working directory are written back
* `worker.py`      `WorkerFile`: a worker's decisions over its run's file of records on its host

What does what they decide:

* `frames.py`      the frames on the worker's stdin and stdout, and the JSON of a launch and its result
* `serve.py`       `contraagent worker`: the worker, on its host
* `client.py`      `WorkerClient`: the run's side of one worker, its process and its connection
* `backend.py`     `RemoteBackend`: a coding agent whose launches a worker runs, in a copy of their own
* `workers.py`     `Workers`: a run's workers by name, each started at its first launch
"""
