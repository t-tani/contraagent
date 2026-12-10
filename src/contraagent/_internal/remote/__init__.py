"""Coding agents run by a worker on another host or in a container, the queue, the checks and the
records staying in the run's process.

* `connection.py`  `Connection`: the launches sent to one worker, which frame ends which, the
                   deadline on the run's own clock, and when the connection is cut
* `mirror.py`      `Mirror`: which changes of a worker's copy of a working directory are written back
* `worker.py`      `WorkerFile`: a worker's decisions over its run's file of records on its host

Each decides and does nothing else; `lean/Contraagent/Remote/` describes the three.
"""
