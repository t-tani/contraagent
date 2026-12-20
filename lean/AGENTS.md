# contraagent lean

The Lean specification of contraagent, a Lake package: definitions that describe
what modules of the Python package do, and theorems about them. `README.md` lists
the modules it describes and how it is checked against them. The root `AGENTS.md`
applies here too.

## Commands

[elan](https://github.com/leanprover/elan) installs the Lean that `lean-toolchain`
names. Run these in `lean/`:

```
lake build --wfail                     # every file and every proof; a warning fails it, so a `sorry` does
lake exe contraagent-lean vocabulary   # the names shared with the code, as tests/lean/vocabulary.json holds them
lake exe contraagent-lean queue        # plays the scenarios of the work queue given on its input, one JSON line each
lake exe contraagent-lean router       # the same for the failover breaker
lake exe contraagent-lean resume       # the same for what a resume skips
lake exe contraagent-lean graph        # the same for the task graph
lake exe contraagent-lean capacity     # the same for the host's room
lake exe contraagent-lean pool         # the same for a credential pool
lake exe contraagent-lean rests        # the same for the credential rests
lake exe contraagent-lean services     # the same for a run's services
lake exe contraagent-lean attempt      # the same for the attempts of agent tasks
lake exe contraagent-lean hub          # the same for the hub's logs
lake exe contraagent-lean relay        # the same for the relay
lake exe contraagent-lean flow         # the same for the flow driver
lake exe contraagent-lean prune        # the same for the hub's retention
lake exe contraagent-lean blobs        # the same for the hub's blobs while a prune runs beside the relays
lake exe contraagent-lean logs         # the same for a run's log
lake exe contraagent-lean changes      # the same for two tasks' changes patterns
lake exe contraagent-lean notices      # the same for a task's notices
lake exe contraagent-lean emitted      # the same for a task's emitted rows
lake exe contraagent-lean spend        # the same for the run spend cap and the run's spend log
lake exe contraagent-lean checkpoints  # the same for the checkpoints of a Python task
lake exe contraagent-lean connection   # the same for a connection to a worker
lake exe contraagent-lean mirror       # the same for the write-backs of a worker's copies
lake exe contraagent-lean worker       # the same for a run's workers on a host
lake exe contraagent-lean confine      # the same for a kind's confinement
lake exe contraagent-lean money        # the same for the routes the caps of money refuse and what a round is charged
lake exe contraagent-lean trace        # checks the logs of queues that ran, one JSON line each, against what is proved of the queue
lake exe contraagent-lean pipeline     # plays the steps of runs that ran, one JSON line each, on the description of a run
```

Run these at the repository's root:

```
uv run pytest tests/test_lean.py tests/test_lean_scenarios.py   # needs no Lean: the files' names, the shared names, the committed scenarios
uv run pytest -m lean -n0                                        # needs Lean: the committed files are current, fresh scenarios agree, and queues on threads report what is proved
CONTRAAGENT_TRACE=<folder> uv run pytest ...                     # notes what every queue and every run of the test process does; any tests, also -m e2e and -m live
uv run python tests/lean/trace.py <folder>                       # needs Lean: checks what was noted against what is proved of the queue
uv run python tests/lean/run_trace.py <folder>                   # needs Lean: plays each run noted on the description of a run and compares
uv run pytest tests/test_lean_runs.py -n0                        # needs Lean: the runs of the wiring tests and of random flows, noted and played
uv run python tests/lean/queue_scenarios.py                      # rewrites tests/lean/queue_scenarios.jsonl
uv run python tests/lean/router_scenarios.py                     # rewrites tests/lean/router_scenarios.jsonl
uv run python tests/lean/resume_scenarios.py                     # rewrites tests/lean/resume_scenarios.jsonl
uv run python tests/lean/graph_scenarios.py                      # rewrites tests/lean/graph_scenarios.jsonl
uv run python tests/lean/capacity_scenarios.py                   # rewrites tests/lean/capacity_scenarios.jsonl
uv run python tests/lean/pool_scenarios.py                       # rewrites tests/lean/pool_scenarios.jsonl
uv run python tests/lean/rests_scenarios.py                      # rewrites tests/lean/rests_scenarios.jsonl
uv run python tests/lean/services_scenarios.py                   # rewrites tests/lean/services_scenarios.jsonl
uv run python tests/lean/attempt_scenarios.py                    # rewrites tests/lean/attempt_scenarios.jsonl
uv run python tests/lean/hub_scenarios.py                        # rewrites tests/lean/hub_scenarios.jsonl
uv run python tests/lean/relay_scenarios.py                      # rewrites tests/lean/relay_scenarios.jsonl
uv run python tests/lean/flow_scenarios.py                       # rewrites tests/lean/flow_scenarios.jsonl
uv run python tests/lean/prune_scenarios.py                      # rewrites tests/lean/prune_scenarios.jsonl
uv run python tests/lean/blobs_scenarios.py                      # rewrites tests/lean/blobs_scenarios.jsonl
uv run python tests/lean/logs_scenarios.py                       # rewrites tests/lean/logs_scenarios.jsonl
uv run python tests/lean/changes_scenarios.py                    # rewrites tests/lean/changes_scenarios.jsonl
uv run python tests/lean/notices_scenarios.py                    # rewrites tests/lean/notices_scenarios.jsonl
uv run python tests/lean/emitted_scenarios.py                    # rewrites tests/lean/emitted_scenarios.jsonl
uv run python tests/lean/spend_scenarios.py                      # rewrites tests/lean/spend_scenarios.jsonl
uv run python tests/lean/checkpoints_scenarios.py                # rewrites tests/lean/checkpoints_scenarios.jsonl
uv run python tests/lean/connection_scenarios.py                 # rewrites tests/lean/connection_scenarios.jsonl
uv run python tests/lean/mirror_scenarios.py                     # rewrites tests/lean/mirror_scenarios.jsonl
uv run python tests/lean/worker_scenarios.py                     # rewrites tests/lean/worker_scenarios.jsonl
uv run python tests/lean/confine_scenarios.py                    # rewrites tests/lean/confine_scenarios.jsonl
uv run python tests/lean/money_scenarios.py                      # rewrites tests/lean/money_scenarios.jsonl
```

## Files

- `Contraagent/<Layer>/<Module>.lean` describes
  `src/contraagent/_internal/<layer>/<module>.py`, under the module's name in Lean's
  case (`resume_from.py` is `ResumeFrom.lean`). It holds definitions, and its first
  comment names the module and says what it leaves out.
- The theorems about a description are in files below
  `Contraagent/<Layer>/<Module>/`.
- A file imports only files of its own layer and of the layers that `_internal` lets
  that layer import.
- Every declaration is in the namespace `Contraagent`.
- `Conformance/<Module>.lean` plays scenarios on the description of that module:
  it reads a scenario from JSON and prints what the description reports. Only this
  library and `Main.lean` import Lean's JSON; the specification imports neither.
- `Main.lean` is the executable `contraagent-lean`. No file imports it.
- `Contraagent.lean` is the module another Lake project imports (`import Contraagent`): it imports
  `Pipeline/Pipeline/Order.lean`, which imports `Pipeline/Pipeline/Steps.lean`, the words of flow
  code's run steps and the promises in them, which imports `Pipeline/Pipeline/Promises.lean`; and
  `Runs/Checkpoints/Found.lean`; and it declares nothing. A promise that flow code relies on is stated
  in `Promises.lean`, and in the words of `Steps.lean` when they can say it. The names that
  `src/contraagent/docs/compatibility.md` lists ("The Lean specification") are public: rename one,
  or change a statement, only with a changelog fragment, and rewrite `tests/lean/package.api.txt`
  (`uv run python tests/lean/package.py`). A new promise goes into that list.
- `lakefile.toml` builds `Contraagent.lean` and every file under `Contraagent/` and
  `Conformance/`, so no file needs to be listed anywhere.

A module is described when it decides which work runs, when, or whether it runs
again: a run's logs and its journal, the schedulers, the flow driver, the task graph,
resume, failover, capacity, the test of two tasks' `changes` patterns that keeps
them apart, the credential pools and rests, the services, the hub's copies of a log and
what its retention removes, a worker's connection, its copies' write-backs and its records, and
what a confined launch may read, write and connect to and when one is refused, and which
routes the caps of money refuse and what a launch round is charged. A
module that reads an agent's output, checks a file against a schema, counts tokens
or draws the monitor is not described.

## Names

A name is the code's name in Lean's case: `TaskResult`, `deadlineAt` for
`deadline_at`, `Stop.deferred` for `STOP_DEFERRED`. A word of the glossary
(`src/contraagent/docs/concepts.md`) keeps its meaning here. "Contract" and "model"
are words of the glossary, so they name nothing of the specification itself.

## Definitions and proofs

- A structure holds the fields that the described module decides by, each under the
  type that matches the code's: a string for a string, a list for a tuple, `Option`
  for a value that may be `None`.
- A time or a length of time is an integer (`Time`, `Duration`). The unit is left
  open.
- A definition that says what the code computes is a function that runs. No
  definition is `noncomputable`.
- A function is one method of the code. What the method reads from outside is an
  argument: the clock's reading, and the answers of the callbacks as a record of
  functions. A loop of the code that has no bound takes the number of its rounds
  as an argument.
- What the code reports is part of the state the function returns, so a theorem can
  speak about everything that was reported.
- No proof is left open, and no axiom is added: no `sorry`, no `axiom`, no
  `native_decide`. What the specification assumes of its surroundings (a runner, a
  clock, a digest that does not collide) is a hypothesis of each theorem that needs
  it. A file of theorems ends with `#guard_msgs in #print axioms` on its main
  theorem, so the build fails when the theorem comes to rest on another axiom.
- A property that must hold in every state is proved for each function of the
  description, and then for every state the functions reach (`Reachable` in
  `Dispatch/Queue/Keys.lean`). State it with counts and `≤` where it can be:
  `omega` then closes each case once `simp` has named the counts.
- A description builds on the definitions of the descriptions it needs. It holds another
  description's state as a field and changes it only through that description's
  functions and `Reachable` steps. It defines no second structure, flag or step type for
  state that another description holds: a stand-in does not inherit the laws proved of the
  real one, and stays as it is when the real one changes.
- A property that spans descriptions is proved on the description of the module that
  joins them in the code (`Pipeline/Pipeline.lean` for `pipeline/pipeline.py`, which
  joins the queue, the flow driver, the graph, the notices, the emitted rows and the
  journal), from each description's own theorems. A report of one description, such as
  the queue's `finished` event, is the input of the other.
- The package depends on Lean's core library and `Std` only.

## Assumptions and their tests

No proof covers what the specification assumes of the outside: the hypotheses that a theorem
takes (`FlowDecides`, and the others that `Pipeline/Pipeline/Promises.lean` lists under "What
the promises assume of the outside"), and the values that a description takes from the outside
as given and no description computes, such as a task's fingerprint (`PipelineEnv.task`,
`ResumeEnv.fingerprintOf`). So each one is paired with the code that makes it hold, and with a
test that compares that code with a ground truth: what the kernel, the flow loop, another
process or the provider does, not what the code expects of it. A test of chosen cases that
checks the code's own answers is not such a test. The lists below name every assumption: a new
one goes into the first, with its code and its test, or into the second, in the same change.

These pairs exist:

- `FlowDecides`: `pipeline/reads.py`, which `contraagent check` runs, against the flow loop's
  refusals of a wait for a time and of a thread as flow code runs
  (`tests/test_flow_reads_runtime.py`).
- `LocalGroupStops`: `backends/process.py`, `platform/groups.py` and `platform/reaper.py`,
  against the host's processes, of which none of a launch is alive once it returned
  (`tests/test_runtime.py`, `tests/test_platform.py`).
- `WaitsOver`: `remote/client.py`, against the coding agent's process on the worker
  (`tests/test_remote.py`).
- `KernelEnforces`, `EgressResolves` and `BwrapMounts` (H1, H4, H5 of
  `Remote/Confine/Assumptions.lean`): a confinement's plan and bubblewrap's arguments, against
  what the kernel and the egress refuse a confined coding agent and the child it starts, over
  real sockets (`tests/test_confined.py`). `MeasuredAsSeen` (H2) is the canary's own
  measurement on the worker's host.

These have no such test yet:

- A task's fingerprint: that it changes when what defines the task's work changes, and only
  then (`pipeline/spec.py`, `pipeline/digests.py`, `dispatch/identity.py`).
  `tests/test_identities.py` checks chosen cases, and that another process makes the same
  digest; no test compares the digests of two definitions with what the two do.
- `MeteredTrue` and `ReportsTrue`: the backends' tests compare what the code reads with a
  coding agent's recorded output (`tests/test_claude_wire.py` and the others), not with what
  the provider charged.
- `IdsApart`: the random bits of `uuid4` make a collision unlikely, which no test can show.
- `HostPlay`, `InLaunchGroups` and `LeaseFacts` (`Pipeline/Pipeline/Workers.lean`), and
  `NoOutsideActs`, `WorkerAsInstalled`, `OnePathPerFile` and `NoHiddenAlias` (H3, H6, H7, H9):
  facts of the worker's host, its kernel and its network.

## Changing a described module

A pull request that changes what a described module decides changes its Lean file
too: the committed scenarios fail on the code until both agree. Decide which of the
two is right before changing either, and do not make the player of a scenario, on
either side, hide a difference.

After changing a name that both sides share, a description that scenarios play, or
a generator of scenarios, rewrite the committed files:

```
lake exe contraagent-lean vocabulary > ../tests/lean/vocabulary.json   # in lean/
uv run python tests/lean/queue_scenarios.py                            # at the root
uv run python tests/lean/router_scenarios.py
uv run python tests/lean/resume_scenarios.py
uv run python tests/lean/graph_scenarios.py
uv run python tests/lean/capacity_scenarios.py
uv run python tests/lean/pool_scenarios.py
uv run python tests/lean/rests_scenarios.py
uv run python tests/lean/services_scenarios.py
uv run python tests/lean/attempt_scenarios.py
uv run python tests/lean/hub_scenarios.py
uv run python tests/lean/relay_scenarios.py
uv run python tests/lean/flow_scenarios.py
uv run python tests/lean/prune_scenarios.py
uv run python tests/lean/blobs_scenarios.py
uv run python tests/lean/logs_scenarios.py
uv run python tests/lean/changes_scenarios.py
uv run python tests/lean/notices_scenarios.py
uv run python tests/lean/emitted_scenarios.py
uv run python tests/lean/spend_scenarios.py
uv run python tests/lean/checkpoints_scenarios.py
uv run python tests/lean/connection_scenarios.py
uv run python tests/lean/mirror_scenarios.py
uv run python tests/lean/worker_scenarios.py
uv run python tests/lean/confine_scenarios.py
uv run python tests/lean/money_scenarios.py
```

A run of `Pipeline.run_async` is checked as it ran: `tests/lean/run_trace.py` notes each
step of `PipelineState.Reachable` that the run made, with what the outside answered in it, and
`lake exe contraagent-lean pipeline` plays the steps (`Conformance/Pipeline.lean`). A change of
how the run joins its parts (`pipeline/pipeline.py`, `execution/run.py`, the logs of `runs/`)
that the description does not make fails `tests/test_lean_runs.py`, and so does a change of
`Pipeline/Pipeline.lean` that the code does not make. The steps flow code observes are made at
the code's own points (`dispatch/steps.py`), which `run_trace.py` watches as
`contraagent.testing.RunSteps` does; the other hooks of `run_trace.py` wrap methods of the code by
name: a method they wrap that is renamed, or that gains a step of the description, changes there
too.

A scenario of the flow driver holds the calls that a run of its flow made on the
driver. A change of `dispatch/flow.py` that changes those calls makes the committed
file stale too, and the same command rewrites it.
