"""Environment variables set on every agent launch.

They are the protocol between three parts that never import each other at
run time: the runner that sets them (`execution/runner.py`), the hook a task
plugin runs inside the agent (`contraagent call validate`), and the monitor,
which maps a live process back to its run and task without parsing its
command line.
"""

from __future__ import annotations

#: Every variable below starts with this.
PREFIX = "CONTRAAGENT_"

RUN = "CONTRAAGENT_RUN"
TASK = "CONTRAAGENT_TASK"
KIND = "CONTRAAGENT_KIND"
UNIT = "CONTRAAGENT_UNIT"
#: The interpreter a plugin's hook should run `python -m contraagent` with.
PYTHON = "CONTRAAGENT_PYTHON"
#: The task's call file (`contraagent._internal.contracts.calls`): its parameters and output
#: contract. The params reach an agent only there: a value in the environment counts toward
#: the operating system's limit on a launch's arguments and environment.
CALL = "CONTRAAGENT_CALL"
#: The corrections a round may still make (`max_corrections` less those made before it): a
#: stop hook that sends the output's errors back makes one, so at 0 it lets the agent stop.
CORRECTIONS_LEFT = "CONTRAAGENT_CORRECTIONS_LEFT"
#: The task's notices log (`runs.notices`), which its coding agent's notice hooks read.
NOTICES = "CONTRAAGENT_NOTICES"
#: The session of the coding agent a launch is a round of: notices are handed to it, and the
#: rows it emits are recorded as its (`runs.emitted`).
SESSION = "CONTRAAGENT_SESSION"
#: The attempt of the task a launch is a round of (`Task.attempt`, from 0), which the rows it
#: emits are recorded as of; contraagent's MCP server reads it (`contraagent call serve`).
ATTEMPT = "CONTRAAGENT_ATTEMPT"
#: The session's mark, which the notices handed to it carry (`runs.notices.told_of`).
NOTICE_MARK = "CONTRAAGENT_NOTICE_MARK"
#: For a launch on a worker, the Unix socket through which contraagent's MCP server and notice
#: hooks send their requests to the run (`remote.requests`), in place of the run's logs, which
#: the worker's host does not have.
REQUESTS = "CONTRAAGENT_REQUESTS"
#: The bash a plugin's hook scripts run under, set where it is not the `bash` on PATH
#: (on Windows, the one of Git for Windows: `commands.bash`).
BASH = "CONTRAAGENT_BASH"

#: The start of the variable that holds the address of a service the task claims
#: (`service(name)`).
SERVICE_PREFIX = "CONTRAAGENT_SERVICE_"


def service(name: str) -> str:
    """The variable that holds the address of the service claim name `name` stands for:
    `CONTRAAGENT_SERVICE_` and the name in capitals, each character but a letter or a
    digit turned into `_` (`db:alpha` -> `CONTRAAGENT_SERVICE_DB_ALPHA`)."""
    return SERVICE_PREFIX + "".join(c if c.isascii() and c.isalnum() else "_" for c in name.upper())
