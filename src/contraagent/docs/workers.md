# Workers: coding agents on another host

A kind's launches can run on a **worker**: a process on another host, or in a container,
that starts the kind's coding agent there. The flow, the queue, the checks of each output
and the run's records stay in the pipeline's process, on this host. Only the coding agent's
process runs on the worker's host, in a copy of what the launch needs.

Use a worker when a task's coding agent needs another host's environment (an operating
system, a GPU, a network, a build), or when it must not reach this host. On this host, a
task's coding agent runs as the user who runs the pipeline and reaches what that user
reaches ([What a task's coding agent can reach](security.md#what-a-tasks-coding-agent-can-reach)).
A worker is the way to keep it apart.

## Start a worker

The run starts each worker with a command whose stdin and stdout carry the connection, and
the command runs `contraagent worker` on the worker's host:

::code{file="examples/reference/pipeline.toml" from="[workers.gpu]" to="# --- the pipeline's own tables"}

- The worker's host runs Linux or macOS, with the same version of contraagent as the
  run: a worker of another version refuses the connection. `uvx contraagent@<version>
  worker` in the command runs that version without installing it.
- The coding agents that the kind's routes name are on the worker's `PATH`, logged in as
  the worker's user.
- Nothing but the worker writes to the command's stdout. A login shell that prints a
  message on SSH breaks the connection; so does a `docker run` without `-i`.
- `ssh -a -x` gives the worker's host no way back to this host, and `ServerAliveInterval`
  makes SSH notice a connection that went silent.

The run starts a worker at the first launch of a kind that runs on it, and ends its
connection when the run ends. A worker keeps its files under
`~/.cache/contraagent/workers/<run uid>/<worker name>/` on its host
(`$XDG_CACHE_HOME`, when set, in place of `~/.cache`).

## Run a kind on a worker

`worker` in a kind's task table names the worker, as `agent` names its coding agent.
`[defaults]` gives the worker of every kind without its own, and
`agent_task(..., worker=)` the kind's default, which the config outranks. A kind with no
worker runs on this host.

Every hop of the kind's failover chain runs on its worker: a hop changes the coding agent,
the model or the credential, never the host. A run checks the kind's worker when it routes
the kind, and refuses a kind that names a worker with no `[workers.<name>]` table.

## What goes to the worker and what comes back

Each launch runs in a copy on the worker's host. The run sends what the launch needs, by
content: the plugin directories, the call file, the input files that the call file names,
the files that the launch's settings, MCP servers and attachments name, and the task's
output file as it is. Each path of the launch, and each such path in the prompt, the call
file and the environment, is written as its place in the copy, so the coding agent finds
every file where its call file says.

While the launch runs, its transcript comes to the run's `streams/` as the agent writes it,
and the monitor shows it as for any launch. When the worker reports that the launch ended,
the task's output file comes back to the run's `out/`, and the run checks it there. A
correction round, or a continuation round, runs in the same copy, in the session of the
round before it.

A run records where each attempt ran: its journal row, each of its hops and each line of
`launches.jsonl` name the worker (`worker`), empty for this host. In a run where an attempt
ran on a worker, the monitor shows the worker of each attempt beside its identity, in the
history and in the task's attempts. A launch's command line and working directory, at the
head of its transcript, are those of the worker's copy. While a launch runs, the worker reports
its processes every two seconds, the run keeps the last report in `remote/<key>.json`, and
the monitor (and a hub) shows them as the launch's processes, with their pids on the worker's
host.

Nothing else comes back. A launch that the run ends itself leaves the run's files as they
were: one past its deadline (`timeout_s` and the worker's `grace_s`), one whose task was
cancelled, and one whose connection was cut. The run gives such a launch its stop
(`timeout`, `launch_failed`) without the worker's word, and takes no output of it.

## What a worker does not do

- A kind that declares `changes` does not run on a worker: the files it changes in the copy
  do not come back. The run refuses such a kind.
- The run sends the input files that the call file names, not the input roots whole.
- The preflight does not probe a kind on a worker: its coding agent is on the worker's host,
  and the kind's first launch is its probe.
- Credentials are the worker's. `ambient` is the login of the worker's host, and a
  secret's `env:` and `file:` name the worker's environment and files. The account a
  credential bills is unknown to the run, so a quota cap does not rest a credential of a
  kind on a worker.
- A service's address and an MCP server's command are what the run gives: an address of
  this host does not reach the worker's host, and the command of a local MCP server runs on
  the worker's host.

## What keeps this host apart

A task's coding agent has a shell on the worker's host, so it can stop the worker or write
to the connection in the worker's place. The run therefore trusts the worker for nothing it
decides. Whatever the worker sends:

- a launch ends by its deadline on the run's own clock, and the run waits at most
  `kill_grace_s` more for the worker to stop it before it cuts the connection;
- only the task's output file comes back, only for a launch whose end the worker reported
  before the run ended it, and the run checks it as any output;
- the run sends no launch of a task, or in a copy, while the worker has not said that an
  earlier launch of the same has ended.

That no process of a launch is left on the worker's host holds while the coding agent cannot
reach the worker: it cannot stop the worker's process, change its file of records or write to
its connection. The worker stops every process group it started when its connection ends,
and a worker that starts stops what a worker before it of the same run left. Two setups give
the worker that ground:

- A container that the command starts for the run (`docker run --rm -i ... contraagent
  worker`): the worker is its first process, and the container ends with it.
- A worker that runs its coding agents as another user of its host, which cannot signal
  the worker or write its files.

Where the worker and the coding agent run as one user in one place, a process that the
agent starts on its own can outlive the connection, and only the run's side holds.

## Times

`grace_s` is how long past a launch's `timeout_s` the run waits for the worker's end
(30 seconds); `kill_grace_s`, how long the run waits for the worker to stop a launch it
ended, a deadline or a cancel, before it cuts the connection (30); `start_timeout_s`, how
long the worker may take to answer once its command starts (120). A connection that was cut
is not used again: the next launch starts the worker's command again.
