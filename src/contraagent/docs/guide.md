# Guide

This page is for the one who writes a pipeline: usually a coding agent that a
person asked for it. contraagent's API is newer than any model's training data, so
read the topic before writing the code, and check what you wrote with
`contraagent check`. The [tutorial](tutorial.md) builds a pipeline step by step.
This page is the short form, with the decisions and the pitfalls.

A pipeline has three parts: the **interface** of each task, in Python; the
**implementation** of each agent task, a plugin the coding agent loads itself;
and the **flow**, a plain function that calls the tasks. The demo is all three:

```
examples/demo/
  tasks.py        the interface (agent tasks, Python tasks) and the flows
  checks.py       a check run as a command (a CommandValidator's program)
  plugins/docs/   the implementation, loaded by the coding agent itself
  pipeline.toml   routing: which coding agent and model each kind runs on
  test_demo.py    the flows checked and tested without spending tokens
  run.py          runs the flow and serves the monitor
```

`python -m contraagent.docs.examples.demo.run` runs it on a demo agent (no
coding agent needed) and serves the monitor on http://127.0.0.1:8787 (`--port`
for another port).

## Steps

1. **Models.** The pydantic models a task takes and leaves behind, at the top
   level of an importable module. → [Contracts](contracts.md)
2. **Agent tasks.** `agent_task(...)`: the interface, naming its plugin and
   role, its output and its validators. Its budget is the config's, 50 turns and
   600 seconds a launch by default. → [Tasks](tasks.md)
3. **Plugin.** `contraagent plugin new plugins/<name>`, then the procedure in
   `agents/<role>.md`, then `contraagent plugin lint`. → [Plugins](plugins.md)
4. **Python tasks.** `@python_task` for anything code does deterministically. → [Tasks](tasks.md)
5. **Flow.** A function that calls the tasks. A task is given values: a flow that
   gives a task another task's output is an `async def` function, which receives the
   output at an `await` and passes the value on, and decides what runs next from it.
   A plain `def` flow creates tasks that are independent or ordered with `after=`
   only. → [Tasks](tasks.md)
6. **Config.** Where each kind runs, in TOML. → [Routing](routing.md)
7. **Check.** `contraagent check tasks.py:<flow> --config pipeline.toml --kwargs '{...}'`
   until it prints ✓. → [Checking and testing](testing.md)
8. **Test.** The flow on `contraagent.testing.StubAgent`, in pytest. → [Checking and testing](testing.md)
9. **Run.** A run on the coding agents spends tokens, so the person who asked for
   the pipeline starts it, unless they ask the agent to. `contraagent run` takes the
   arguments `check` took (`--run-id`, `--resume`
   to continue one), or `Pipeline(config).run(flow, ...)` from a program for what a
   command line cannot pass: a journal column (`row_extras`), a `quota_rule`, scopes,
   enrichers, its own backends, `env`, `services`, `mcp_servers`
   (`examples/runner/run.py` lists them). A check of such a pipeline is
   `Pipeline(config, ...).check(...)` from a program too. The person
   watches it in the monitor. → [Tasks](tasks.md), [The monitor](monitor.md)
10. **Improve.** `contraagent diagnose runs/<run>` says what a run's records show to
    change, kind by kind: the checks that sent outputs back, the limits that stopped
    launches, the tool calls refused. Change one part, run the changed tasks again
    with `--resume-from`, and compare the two runs with `--against`. → [Improving](improving.md)

## Concepts of a flow

A flow's author learns the concepts below, each when the flow needs it. A first flow needs
three of them: the tasks, the flow, and running it. A kind with no task table runs on the
default budget, so the first flow needs no config. The next four come with most pipelines.
The last six are for special cases, and [Tasks and flows](tasks.md) explains them in its
second part.

| Concept | What the author writes | Where it is explained |
|---|---|---|
| Tasks | `agent_task`, `@python_task`, the output model, `validators` | [Agent tasks](tasks.md#agent-tasks), [Python tasks](tasks.md#python-tasks) |
| The flow | `Pending`, `await`, `TaskFailed`, `asyncio.gather`, `asyncio.TaskGroup`, `max_passes` | [The flow](tasks.md#the-flow), [Failures](tasks.md#failures-the-run-keeps-going) |
| Running and resuming | `Pipeline`, `contraagent run`, `RunReport`, `outside_state`, `on_resume` | [Running a flow](tasks.md#running-a-flow), [What a resume does](tasks.md#what-a-resume-does) |
| A task call's identity | `<kind>-<unit>~n`, `.options(key=)`, `after` | [Call options](tasks.md#call-options) |
| Task tables and the run table | `[tasks.<kind>]`, `table=`, `[run]` | [Task tables and the run table](tasks.md#task-tables-and-the-run-table), [Routing](routing.md) |
| A pipeline's own records | `contraagent.log`, `contraagent.save`, `contraagent.pipeline_table` | [A pipeline's own records](tasks.md#a-pipelines-own-records) |
| Checking and testing | `contraagent check`, a stub run, `StubAgent` | [Checking and testing](testing.md) |
| A running task's rows, questions and notices | `emits=`, `asks=`, `answers=`, `async for item in pending`, `ask.answer`, `pending.notify` | [Rows, questions, notices and answers](tasks.md#rows-questions-notices-and-answers) |
| Arrival order | `contraagent.arrivals` | [Choosing by arrival order](tasks.md#choosing-by-arrival-order) |
| Time boxes | `contraagent.time_box`, `shield=True`, `box.expired`, `TaskDeferred` | [Time boxes](tasks.md#a-deadline-over-part-of-a-flow-time-boxes) |
| Cancelling | `pending.cancel`, `.options(cancel_unawaited=True)` | [Cancelling a task](tasks.md#cancelling-a-task) |
| Checkpoints | `contraagent.checkpoint` | [Checkpoints](tasks.md#checkpoints) |
| Claims and services | `claims=`, `Pipeline(services=)`, `service_address`, `restart_service`, `service_stop_cause` | [Claims](tasks.md#claims-one-task-at-a-time-on-a-name), [Services](tasks.md#services-a-server-that-the-tasks-of-a-claim-share) |

## Decisions

| Decision | Choice |
|---|---|
| Agent task or Python task? | Python when code can do it deterministically (preparing inputs, merging results); an agent task for reading, judging, writing. |
| Output: a model, `str` or rows? | A model for anything a task or a program reads next; `str` for a document; `Rows[Row]` for a list that grows as the agent works, one row per line, which the flow receives at the task's end. → [Contracts](contracts.md#rows) |
| Work that can start on part of a task's work? | The task emits rows while it runs (`emits=Model`), and the flow starts the work on each row as it comes (`async for row in pending`); `pending.cancel(reason)` stops the task once the flow has enough. → [Tasks](tasks.md#reading-rows-and-questions-in-flow-code) |
| A running task told of something? | A notice: `pending.notify(text)` from flow code, whose `await sent` says whether a session took it; `contraagent notice send` from a person. → [Tasks](tasks.md#notices) |
| A running agent task that needs flow code to do something before it goes on? | A question: its kind declares `asks=` and `answers=` models, the task asks and waits (the stub agent asks with `contraagent.testing.asks`), and flow code reads each question with the task's rows (`async for item in pending`), does the work, in a Python task for example, and sends the answer (`ask.answer`). Work that need not wait is an emitted row and a notice. → [Tasks](tasks.md#answering-a-question) |
| Input from a person while the run goes on? | A Python task that reads its notices (`contraagent.notices()`) and emits each as a row, which the flow reads. → [Tasks](tasks.md#a-python-task-that-reads-its-notices) |
| A long task that may run out of time? | `partial_on=["timeout", "stalled"]` keeps what it wrote when that passes its checks, as a partial result. → [Contracts](contracts.md#a-launch-stopped-for-its-time) |
| A server that several tasks use? | A service that a claim name stands for (`Pipeline(services=)`); the runner starts and stops it. → [Tasks](tasks.md#services-a-server-that-the-tasks-of-a-claim-share) |
| A rule the schema cannot express? | A validator; a `CommandValidator` when the agent should also run it before it stops. → [Contracts](contracts.md) |
| A rule about the output and the input together? | A validator that takes `params` (or a `CommandValidator` given `{call}`). → [Contracts](contracts.md) |
| Order without passing data? | `.options(after=[...])` on the later task. |
| What runs depends on results? | An `async def` flow: `await` a task call and receive its output there; loops, branches and fan-outs are plain Python and asyncio (`asyncio.gather`). → [The flow](tasks.md#the-flow) |
| A one-off task with no plugin? | `agent_task(..., instructions=...)`; a plugin for anything kept. |
| Where may a task's data go? | `requires=` traits in code; credentials in the config. → [Routing](routing.md) |

## Pitfalls

- An output model in the script you run, inside a function, or under a name its
  module binds to another object (a second `class Report`, or a `create_model` model
  named like a class of the module): the agent's own check cannot import it.
- A Python validator runs in the runner only, so the agent hears of its errors in
  a correction round. A rule the agent should meet before it stops is a
  `CommandValidator` (given `{call}` when it needs the params).
- A budget or a model in `agent_task(...)` as its own argument: they are keys of the
  kind's task table, in `[tasks.<kind>]` of the config or `agent_task(..., table={...})`.
- A relative `plugin=` path is relative to the file that calls `agent_task`. A
  function in another directory that calls `agent_task` for its callers takes an
  absolute path from them: `Path(__file__).parent / "plugins/review"`.
- Task knowledge in a prompt or in Python: it belongs in the plugin's role.
  Per-task data belongs in params: the agent reads it from its call file.
  Nothing in a plugin names a run, a unit or a file path.
- The same kind on the same unit from two flow calls needs `.options(key=...)`; within one
  flow call the second is numbered (`<kind>-<unit>~2`). A key given with `.options(key=...)`
  names one task: a second call with it gives the first one's task.
- A coroutine never awaited never runs: `await sub(u)`, or
  `asyncio.gather(sub(u), ...)` for flow calls of their own, not `sub(u)`.
  `contraagent check` reports a coroutine never awaited as an error, the run logs
  a warning, and mypy, pyright and ty report it too.
- Flow code must take the same path for the same outputs, or a resumed run
  creates different tasks: a random choice, the clock, a file or a variable of the
  environment belongs in a Python task. `contraagent check` reports such a read in flow
  code as an error, and a comment `# contraagent: allow clock: <reason>` on its line allows
  one that decides nothing, as [What flow code keeps to](tasks.md#what-flow-code-keeps-to) says.
- Flow code between two `await`s runs on the thread of the event loop that
  schedules every task: heavy work there stalls the run, and belongs in a Python
  task. So do waiting and I/O: flow code runs on an event loop with no clock, no
  threads and no I/O, so `asyncio.sleep(5)`, `asyncio.timeout(5)`,
  `asyncio.to_thread` and an async client raise `TypeError` at their `await`.
- A flow awaits task calls and flow calls, with `await`, `asyncio.gather` and
  `asyncio.TaskGroup`; not `asyncio.wait`, `as_completed`, `shield`, `Queue` or
  `Event`. They are not refused, but a branch on what finished first takes another
  path on a resume. A flow that decides by what finished first reads the tasks through
  `contraagent.arrivals`, which records that order for a resume, as
  [Choosing by arrival order](tasks.md#choosing-by-arrival-order) says. A flow call that waits for what can never come is closed
  once no task is left to run, with an error that names the line where it waits.
- A failed task stops the rest of the flow call that awaits it, also work that does
  not need its output. One flow call per unit, gathered with
  `asyncio.gather(..., return_exceptions=True)`, keeps a failure to its unit; every
  other unit, and every task already queued or running, goes on. `asyncio.TaskGroup`
  is the choice when the work is all or nothing. An exception of flow code's own (a
  bug, `TooManyPasses`) caught this way still makes the run not ok.
- Flow code does not call `Pipeline.run` or `asyncio.run`: both raise inside a
  flow. Async code outside a flow runs a pipeline with
  `await Pipeline(config).run_async(flow, ...)`.
- Flow code does not branch on the order in which tasks finish through
  `asyncio.as_completed` or `FIRST_COMPLETED`: a resumed run finishes them in
  another order. A branch on that order goes through `contraagent.arrivals`, whose
  order a resume gives again while the tasks are skipped.
  `asyncio.gather(..., return_exceptions=True)`, inspected by position, tolerates
  failures in the same way in every run.
- Flow code does not branch on the order in which the rows of different tasks come,
  or a row against another task's result, either: a resume gives the rows of a task it
  skips one after another, before its result. The rows of one task come in their order
  in every run, so a decision from them, such as a `break` after the first ten, takes
  the same path. A count that several flow calls share does not; a count kept as the
  items of one `contraagent.arrivals` come does.
- `async for item in pending` is read in the flow call that began it: one in a child
  flow call raises `RuntimeError` there. The child begins its own `async for`, which
  reads every item from the first.
- A `break` out of `async for item in pending` stops reading and cancels nothing: the
  task runs to its end. To stop a task whose rows the flow no longer needs, cancel it,
  `pending.cancel(reason)`, or call it with `.options(cancel_unawaited=True)` and read
  it inside `async with contraagent.arrivals(pending)`. A cancel holds on a resume: the
  task does not run again, and the resume gives the rows it emitted before its cancel,
  then the cancel.
- A Python task that reads its notices (`contraagent.notices()`) runs until its life
  ends, and the run waits for it. A flow that never cancels it, by
  `pending.cancel(reason)` or by leaving an `async with contraagent.arrivals(...)` that
  has it as a source, keeps the run going
  until someone stops it. In a stub run
  it is played and ends at once, unless `--execute` names its kind.
- A Python task runs once, as one task, and does not await tasks. Work that waits
  on tasks belongs in a flow, with its Python steps as separate Python tasks.
- A task is called inside a flow only; `pending.output` is read after the run (an
  async flow receives the output at the `await`).
- An agent task that is given anything declares a params model (`agent_task(...,
  params=ReviewParams)`), and its call passes an instance of it:
  `review(u, ReviewParams(summary=summary))`. A task without one is called `task(u)`.
  Keyword params (`review(u, summary=...)`) raise `TypeError`. A Python task is called
  as its function is, and a function that takes the unit has a parameter `unit: str`.
- A task call's `Pending` given to another task as a param
  (`review(u, ReviewParams(summary=summarize(u)))`) is refused, by a type checker and at
  the call: await it and pass the output (`ReviewParams(summary=await summarize(u))`),
  or give it in `.options(after=[...])` when the second task only has to start after
  the first.
- A task that reads what a task before it (`after=`) changed in the working tree
  declares that state with `outside_state=`: an `after=` task is not part of its
  fingerprint, so a resume would skip it with the old state.
- The library reports through `logging` (`contraagent.*`): configure it at INFO
  to see routing, each task's start and end, correction rounds and model switches.
- Running a flow again under the same run id needs `resume=True` (`--resume`), or another run id.

## Limits

- On macOS and Windows some things differ from Linux
  ([Operating systems](#operating-systems)).
- The coding agents differ in what they enforce, and [Coding agents](agents.md)
  has a row for each difference. In short: Claude Code, Codex, omp and agy run a stop
  hook that continues the session, so on opencode and pi the runner's check and a
  correction round alone hold the output to its contract; Codex runs no light
  launch, and Codex and agy enforce no `max_budget_usd`; only Claude Code, opencode
  and agy enforce `context_budget`; agy keeps neither the project's nor the user's own
  rules, skills, hooks and MCP servers out of a launch, except a light launch.
- A notice reaches a coding agent between two calls of its model, so a long tool
  call holds it back, and a light launch, which loads no hook, is handed only the
  notices sent before it starts. A light launch cannot emit rows. No record says
  whether the model followed a notice.
- A credential rests on a quota only where its coding agent reports quota
  readings, or contraagent reads them: Claude Code, omp, Codex with a ChatGPT
  login, agy with a Google login, and opencode and pi for an `opencode-go` model,
  through the OpenCode Go usage ([Routing](routing.md#quota-caps)). A gateway, an API key or another
  opencode or pi model never rests on a quota.
- omp's credential isolation is verified for the `anthropic`, `openai-codex` and
  `litellm` providers only. A launch opencode runs sees the user's own opencode
  config (`~/.config/opencode`), except a light launch.
- `workload_identity`, `bedrock` and `vertex` follow Claude Code's
  documentation and are not yet checked against the real CLI.
- contraagent writes outside the run directory: its scratch directories under
  `<temp dir>/contraagent-<uid>/`, and pi's and Codex's directories under
  `~/.cache/contraagent/`; in agy's own `~/.gemini/antigravity-cli/` it removes the
  conversations of its launches ([Coding agents](agents.md#directories-outside-the-run)).

## Operating systems

contraagent runs on Linux, macOS and Windows. What differs:

| | Linux, macOS | Windows |
|---|---|---|
| An agent session's processes | a session of its own; stopped by SIGTERM, then SIGKILL | a process group of its own in a Job Object; stopped by CTRL_BREAK, then by ending the job |
| A process that leaves the session | Linux: stopped with the launch by the launch's subreaper; macOS: not stopped | ended with the job |
| The pipeline's process killed outright | a watchdog process stops the sessions still running | the OS ends the job of each session still running |
| The run lock | `flock` | `msvcrt.locking` |
| A coding agent installed by npm (`claude.cmd`) | — | started as the program the batch file runs, so the arguments reach it unchanged; a batch file npm did not make is refused |
| A prompt goes over stdin | past 60,000 bytes in UTF-8 (Linux takes 131,072 for one argument) | past 16,000 UTF-16 code units (a command line holds at most 32,767) |
| A plugin's hook scripts | the `bash` on `PATH` | the bash of Git for Windows: `CONTRAAGENT_BASH`, else `CLAUDE_CODE_GIT_BASH_PATH`, else a `bash` on `PATH` outside `System32`, else the one in Program Files. Claude Code runs its own hooks with it too. Codex runs a hook's command under PowerShell, so a Codex launch has PowerShell start that bash; on a Windows without PowerShell, where Codex uses `cmd.exe`, the hook does not run. Without one, a hook script does not run, and a Codex launch is passed no plugin hooks. |
| A link in pi's agent directory or to a Codex skill | a symbolic link | a symbolic link where the user may make one, else a junction (a directory) or a hard link or copy (a file) |
| Scratch directories | `<temp dir>/contraagent-<uid>/` | `%TEMP%\contraagent\` (`%TEMP%` is the user's own) |
| Codex's sandbox | bubblewrap on Linux, Seatbelt on macOS | Codex's Windows sandbox (`windows.sandbox` in Codex's config) |
| `contraagent hub`, `contraagent relay` | stop gracefully on SIGTERM | Windows sends no SIGTERM |

On macOS the OS shows no process's environment to another process, so the monitor
knows an agent session by the telemetry line in its command line; a session whose
prompt came over stdin shows in the process tree without its task.

The test suite runs on all three. The tests that launch real coding agents and the
hub's end-to-end tests run on Linux.

## The API

The docstrings are the reference. A pipeline imports from the public modules only:
`contraagent` (what the author of a flow writes with: `agent_task`, `python_task`,
`Pipeline`, `Pipeline.check`, validators, the task and result a callback is given, the
errors), `contraagent.config` (what its operator gives: `PipelineConfig` and the run table,
task tables, credentials, routes, budgets, `Overrides`, and the callbacks `QuotaRule`,
`TaskScope`, `ResultEnricher` and `McpServers`), `contraagent.backends` (the coding agents, the call file),
`contraagent.engine` (the runners, schedulers and contracts underneath a pipeline),
`contraagent.plugins`, `contraagent.monitor` and `contraagent.testing`
([Compatibility](compatibility.md) says what is public). `contraagent docs <name>`
prints a public name's signature and docstring (`contraagent docs agent_task`,
`contraagent docs contraagent.config.TaskTable`), as `help(<name>)` does in Python, and
`contraagent docs --path` prints where the documentation is.
