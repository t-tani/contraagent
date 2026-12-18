# Tasks and flows

This topic teaches how to write a flow, in two parts. [What every flow uses](#what-every-flow-uses)
explains the tasks, the flow, the identity of a task call, how a run runs and resumes, the
task tables and the run table, a pipeline's own records, and the checks. A first flow needs
its sections from agent tasks to the resume. [Special cases](#special-cases) explains what a
flow uses only when it needs it, one section for each case, and each of them rests on the
first part only. The [guide](guide.md#concepts-of-a-flow) lists the concepts of both parts
with their names.

The exact rules of each argument, field and method are in the docstrings, which
`contraagent docs <name>` prints: `contraagent docs agent_task`, `contraagent docs
python_task`, `contraagent docs Pipeline.run`. [Concepts](concepts.md) defines each word.

## What every flow uses

A flow declares its tasks, calls them, and receives their outputs. contraagent runs the
tasks, checks each output, and keeps the run's records, so that a resume does only the work
that is left.

### Agent tasks

An agent task is declared by its interface: what it takes (`params`, a pydantic model), what
it must leave behind (`output`: a model, `str` for a text document, or `Rows[Row]`), and the
checks its output must pass. Its implementation is a role of a [plugin](plugins.md), or
`instructions` for a task with no plugin.

::code{file="examples/demo/tasks.py" from="summarize = agent_task(" to="@python_task"}

Each field of the params model is one param, and its `Field(description=...)` tells the agent
what the param is: the agent gets the values and the model's JSON Schema in its call file,
never in the prompt. A task call passes the unit and an instance of the model. The
declaration is typed `AgentTask[SummarizeParams, Summary]`, so a type checker finds a wrong
field or the model of another task before anything runs.

::code{file="examples/demo/tasks.py" from="class SummarizeParams" to="def three_points"}

The declaration says what the task is. Where and how it runs, with its coding agent, model
and budgets, is its kind's [task table](#task-tables-and-the-run-table), which the operator's
config file gives. A kind with no budget runs on 50 turns and 600 seconds a launch, and
`contraagent check` names it. `contraagent docs agent_task` gives every argument; these
topics explain the ones a flow needs only sometimes:

| Arguments | Topic |
|---|---|
| `output`, `params`, `validators`, `output_from`, `unwrap`, `tools=()`, `preserve`, `output_of`, `partial_on` | [Contracts](contracts.md) |
| `plugin`, `role`, `instructions`, `skills_from`, `implementations` | [Plugins](plugins.md) |
| `table`, `requires` | [Routing](routing.md) |
| `on_resume`, `outside_state` | [What a resume does](#what-a-resume-does) |
| `emits`, `asks`, `answers` | [Rows, questions, notices and answers](#rows-questions-notices-and-answers) |
| `claims` | [Claims](#claims-one-task-at-a-time-on-a-name) and [services](#services-a-server-that-the-tasks-of-a-claim-share) |
| `changes`, `keep_failed_changes` | [Files a task changes](#files-a-task-changes) |

### Python tasks

A function decorated with `@python_task` is a task. Its parameters are its params, its return
annotation is its output contract, and an exception it raises fails the task. A task call
calls it as the function is called, and a type checker checks the call. The parameter named
`unit` takes the task's unit. The arguments are JSON values, copied at the call and
converted to the parameters' annotations before the function runs.

::code{file="examples/demo/tasks.py" from="@python_task" to="async def one_review("}

A step with a side effect, such as a fetch, a write outside the run directory or a push,
belongs in a Python task, not in the flow's own body. The run records the task's output, a
resume skips it, and a stub run plays it. A Python task runs in this process and has no
budget, as budgets cap coding-agent launches.

A task that talks to a server may fail for a reason that a fresh attempt cures. `retries` is
the number of fresh attempts after the first, and `retry_on` the exception classes that earn
one:

::code{file="examples/retries/flow.py" from="@python_task(retries=2" to="summarize = agent_task("}

A task whose server stays unavailable may still give the run something to go on with. It
returns `Partial(value, reason=...)`: the task finishes ok with stop `partial`, the flow
receives `value`, and a resume runs the task again, with every task that waits for it. An
agent task ends partial when [a launch stopped for its time](contracts.md#a-launch-stopped-for-its-time)
wrote an output that passes its checks (`partial_on`).

::code{file="examples/partial/flow.py" from="@python_task" to="summarize = agent_task("}

`contraagent docs python_task` gives how the arguments are converted, where the function
runs, and which keys of a task table a Python task reads.

### How a task ends

A result's `stop` says why a task ended: `completed`, `partial`, `invalid_output` (still
off-contract after every correction round), `invalid_input` (nothing launched), a budget
(`timeout`, `max_turns`, `budget`), `cancelled`, and the others that `contraagent docs
contraagent.backends.Stop` lists with their meanings. A task that was never launched,
because a deadline or a cap came first, is `deferred`, which is not a failure.

### The flow

A flow is a function with no decorator. A flow that gives a task another task's output is an
`async def` function: it awaits a task call, receives the checked output, and passes the
value on. A plain `def` function is a flow too, for tasks that do not need each other's
outputs. The demo's `docs` revises each unit's summary until the review approves it, every
unit at once, then writes one report over the units that got through:

::code{file="examples/demo/tasks.py" from="def review_loop("}

A flow keeps these rules:

- A task call queues the task and returns at once a `Pending`, the task's future output.
  `await` gives the output, typed: a `Pending[Summary]` gives a `Summary`. A task that is
  called and never awaited still runs.
- A task is given values, copied as JSON at the call. Pass an output by awaiting it: a
  `Pending` among a task's params raises `TypeError`, which says how to write it. For an
  order with no output passed on, give the task call in `.options(after=[...])`.
- `await sub(...)` runs an `async def` function of flow code in the same flow call. Work at
  the same time is plain asyncio: each item of `asyncio.gather`, `asyncio.TaskGroup` or
  `asyncio.create_task` is a flow call of its own, so flows nest to any depth.
- A task that did not succeed raises `TaskFailed` at its `await`.
  [Failures](#failures-the-run-keeps-going) says what that stops.
- Flow code depends on the order in which tasks finish only through an
  [arrival order](#choosing-by-arrival-order), `contraagent.arrivals`. A resume finishes tasks in another order, so a branch on `asyncio.wait`,
  `asyncio.as_completed` or which exception `gather` raises first can take another path.
- Flow code runs on an event loop of contraagent's own, with no clock, no threads and no
  I/O: `asyncio.sleep(5)`, `asyncio.to_thread` and a socket raise `TypeError` there, with
  what to write instead. Waiting, polling and I/O belong in a Python task, and a deadline
  over part of a flow is a [time box](#a-deadline-over-part-of-a-flow-time-boxes).

`examples/analysis/flow.py` nests three layers of flow calls, with loops inside loops:

::code{file="examples/analysis/flow.py" from="def analyse_bundle(" to="def analyse("}

`contraagent docs Pending` gives what a task call returns and raises, and `contraagent docs
Pipeline.run` how a run drives flow code and what it refuses there.

#### Loops and passes

A pass is one iteration of one loop. A `while` loop of flow code is bounded: a task call in a
pass past `max_passes` (`[run] max_passes`, 10 by default) raises `TooManyPasses`, which names
the loop and the pass. A `for` loop ends with its iterable, and has no bound. `@max_passes(n)`
on an `async def` function gives each `while` loop of its own code the bound `n`, for a loop
that needs another bound than the run's:

::code{file="examples/analysis/flow.py" from="@max_passes(4)" to="def analyse_bundle("}

Each task records the loops around its call site with their passes, and the monitor draws
the tasks of each loop in a box. `contraagent docs max_passes` gives how passes are counted.

### Failures: the run keeps going

A run does not stop at a failure. A task that did not succeed, after its retries, failover
hops and correction rounds, raises `TaskFailed` at each `await` of it. That stops the flow
call that awaits it, from that `await` on, unless its code catches the exception, and each
parent that awaits that flow call, by the same rule. Every other flow call goes on, and each
task that is queued or running runs to its end. `RunReport.ok` is then False, and a resume
runs the failed tasks again.

A failure stops the rest of its own flow call, so a flow gives each unit a flow call of its
own and gathers them with `return_exceptions=True`. A unit that failed stops there, and its
item is the exception:

::code{file="examples/review/flow.py" from="def docs(" to="def publish("}

An exception of flow code's own, such as a bug or `TooManyPasses`, is a flow error wherever it
is caught: `RunReport.flow_errors` lists it, and the run is not ok. When the work is all or
nothing, use `asyncio.TaskGroup`. The first failure closes the group's other flow calls, and
the tasks they created still run to their end:

::code{file="examples/review/flow.py" from="def publish("}

`contraagent docs FlowCall` gives what the run records of a flow call that raised: where it
stopped, and which task stopped it.

### Call options

A task call takes the task's params and nothing else. How the task is run is given by its
call options: `task.options(...)` returns the same task with them, as in
`summarize.options(key="summary-short", priority=2)("alpha", params)`.

- `key` names the task, and its output file, in place of `<kind>-<unit>`.
- `after` lists the task calls or keys the task starts after, with no output passed on.
- `priority` breaks ties in the queue, higher first.
- `credential` names the [credential an agent task runs as](routing.md#a-task-calls-credential),
  in place of its kind's.
- `cancel_unawaited=True` [cancels the task](#cancelling-a-task) once no flow call waits for it.
- `cwd` is an agent task's working directory in place of the run's, such as a
  [git worktree](#a-working-directory-of-its-own-git-worktrees).

The key is the identity of a task call, which the records and a resume go by. A call with no
key is `<kind>-<unit>`, and the same call again in one flow call is numbered, `review-beta~2`,
as a loop needs. A call with a key names one task in the run: a later call with the same key,
in any flow call, gives that task's `Pending` and creates no task, and one with other params
raises `ValueError`. A flow that may name the same work twice, such as an order that a
leading agent emits again, makes the key from the work's own name:

::code{file="examples/orders/flow.py" from="async def run_orders("}

`contraagent docs AgentTask.options` gives the exact rules of each option.

### Running a flow

`contraagent run tasks.py:<flow> --config pipeline.toml --kwargs '{...}'` runs a flow, and
exits 1 when a task or the flow failed. A program calls `Pipeline.run`, or `await
Pipeline.run_async(...)` from async code. Both return a `RunReport`: `ok`, the results by task
key, `failed`, `deferred`, `flow_errors` and `value`, what the flow returned. A deferred task
is not a failure, but a `TaskDeferred` that the flow does not catch ends the flow without its
value, which is a flow error.

A program gives the run id and the resume, as `examples/runner/run.py` does with its
`--run-id` and `--resume`:

::code{file="examples/runner/run.py" from="    runs_dir = Path(args.runs_dir)" to="    for key, result"}

A `Pipeline` argument that is a function or an object, such as `scopes` or `services`, needs
such a program; `contraagent docs Pipeline` lists them. The settings of the whole run are the
config's [run table](routing.md#the-run-table), `[run]`. A run that is stopped stops its
agents, also when its process is killed outright; `contraagent docs Pipeline.run` gives how,
and the rules of a run id.

### What a resume does

A run id that already holds a run is refused unless the run is resumed (`--resume`,
`resume=True`). A resume runs the flow again from its start, by one rule:

- It gives the flow again, from the run's records, what the flow read in the earlier
  invocations, in the order the flow read it.
- It does again what an invocation left unfinished.
- It matches the flow's instructions with the records by their ids, and does not give again
  an instruction that the records hold: a task call by its key, a notice by its id, a time
  box and an arrival order by their flow call and number.

So the flow gets again the output of each task that ended ok, the rows and questions a task
sent, the outcome of each notice, each arrival order, the arrival of each time box's
deadline, and each checkpoint's value. A resume does again a task that failed or was
deferred, a task whose result was partial with every task that waits for it, an attempt that
the end of an invocation cut, and a cancel that came after the flow call had received one of
these results (`contraagent docs Pending.cancel`).

A resume skips a task while its fingerprint is the same and its output still reads under its
output schema. The fingerprint covers the task's kind, unit, key, params and definition, so a
changed param, an edited instruction, role file or function, or a changed output that the
task is given runs it again. Such a task says why in its journal row (`rerun`), and the
monitor shows it. When a task's params changed although nothing it was given changed, the
flow's code took another path for the same outputs: a divergence, which costs a run of the
task and never a wrong result.

A kind steps out of the rule with `on_resume`:

| `on_resume` | What a resume does with the kind's tasks |
|---|---|
| `"keep"`, the default | skips a task that an earlier attempt finished; a task that the end of an invocation cut goes on from the rows it emitted |
| `"start_over"` | as `"keep"`, but a cut task starts over, with no rows |
| `"run_again"` | runs each task again, for a final step that reports or publishes the state of the work |

A task that reads state outside its params and its inputs, such as a backlog file, declares a
function that returns that state as a JSON value, `outside_state=`. Its fingerprint covers the
value, so a resume runs the task again when the state changed:

::code{file="examples/outside/flow.py" from="@python_task(outside_state" to="def topics("}

`contraagent docs OutsideState` gives the rules of that function, and `contraagent docs
Pipeline.run` what a resume compares and what it refuses.

#### What flow code keeps to

A resumed flow takes the path the run took only when it decides by what the resume gives it
again: the outputs of its task calls and flow calls, the rows, questions and notice outcomes
of its tasks, its arrival orders, and its own arguments. A value read from anywhere else may
differ on a resume, and the flow may then create other tasks or wait for what never comes.
`contraagent check` reports each call of flow code that reads such a value:

| The call reads | Such as | What flow code does instead |
|---|---|---|
| `clock` | `time.time`, `datetime.now` | waits through a time box, and takes a time to record from a Python task |
| `file` | `open`, `Path.read_text`, `os.listdir` | reads the file in a Python task, or gives it to a task as an `InputFile` |
| `environment` | `os.environ`, `os.getenv` | reads it in a Python task, or takes it as an argument of the flow |
| `randomness` | `random`, `secrets`, `uuid.uuid4` | chooses in a Python task, or with `random.Random(seed)` of a seed the flow is given |
| `sleep` | `asyncio.sleep`, `time.sleep` | waits through a time box |
| `thread` | `threading.Thread`, `asyncio.to_thread` | runs the work in a Python task |

A read that decides nothing of the path, such as a time that goes only into a log line, is
allowed by a comment on its line: `# contraagent: allow clock: the time goes only into a log
line`. `contraagent docs Pipeline.check` gives every call the check knows, the code it looks
at, and what it cannot see.

#### Resuming from another run

To run a flow again under a new run id, and still not pay again for the work that did not
change, start the new run from the earlier one: `contraagent run ... --run-id docs-2
--resume-from docs`, or `Pipeline.run(flow, run_id="docs-2", resume_from="docs")`. The new run
skips each task that the earlier run finished, by the rule of a resume, and starts from a copy
of its records, its spend among them, so one run spend cap covers the chain of runs. The
working directory is not copied, and the earlier run is only read. [The run
directory](compatibility.md#a-run-that-resumes-from-another) lists every record that a new
run takes over. A [replay](testing.md) is something else: it plays each task's recording and
spends nothing.

### Task tables and the run table

Where and how a task runs is not part of its declaration. It is its kind's task table, the
config file's `[tasks.<kind>]`, over the defaults that the declaration gives as `table={...}`:
the kind's coding agent, model, credential, failover chain, budgets and caps. The config
outranks the declaration key by key, and a task call's `.options(credential=)` outranks both.
`contraagent docs contraagent.config.TaskTable` lists the keys, and [Routing](routing.md)
says what each one does.

The settings of the whole run are the config's run table, `[run]`: how many tasks run at
once, the bound of a `while` loop's passes and the run's deadline among them, as
[the run table](routing.md#the-run-table) lists. A program gives it as `Pipeline(config={"run": {...}})`.

A flow that creates a task for each result, such as one for each row that another task
emits, creates as many tasks as the results hold, so a task's own spend cap does not bound
what the run costs. `max_run_spend_usd` in `[run]` does: once the run has spent it, across its
resumes, each task not yet run is deferred, and the flow receives `TaskDeferred`.
[Budgets](routing.md#budgets) gives its rules, and what a cost is on a flat-rate login.

#### Concurrency: how many tasks run at once

A task whose dependencies are done starts once three limits all have room: the run's slots
(`[run] max_concurrent`, 4 by default), which every running task takes, an agent task or a
Python task alike; the `max_concurrent` of an agent task's kind; and the
[claim capacity](#claims-one-task-at-a-time-on-a-name) of each name it claims. A task that cannot start
does not hold back the tasks after it.

A long computation in a Python task holds its slot while it computes, so four of them keep
every agent task waiting. Give such computations a bound of their own with a claim: each
claims one name, whose capacity is how many compute at once, and `max_concurrent` is that
number plus the agent tasks that should run beside them. The computation itself runs in a
child process, since a Python task runs under this process's interpreter lock:

::code{file="examples/concurrency/flow.py" from="#: Two measurements" to="class Stats("}

::code{file="examples/concurrency/flow.py" from="@python_task" to="summarize = agent_task("}

::code{file="examples/concurrency/flow.py" from="def pipeline("}

Among the ready tasks, the queue starts first those with the longest work after them, which
it estimates from earlier runs; a task's `priority` breaks ties only. `contraagent docs
contraagent.engine.JournalEstimates` gives how.

### A pipeline's own records

Flow code and Python tasks keep what the pipeline wants to see of a run in the run itself,
in its `pipeline/` folder. `contraagent.log(name, row)` appends a row to the pipeline log
`pipeline/<name>.jsonl`, and `contraagent.save(name, value)` writes a JSON value as the
pipeline document `pipeline/<name>.json`. `contraagent.pipeline_table(name)` reads the
pipeline's own settings, the `[pipeline.<name>]` table of the run's config file. A
[panel](monitor.md#your-own-views-panels) of the monitor shows the records.

::code{file="examples/panels/records.py" from="@python_task" to="def words("}

`contraagent docs log`, `contraagent docs save` and `contraagent docs pipeline_table` give
where each one writes or reads, also in a check. In a stub run, a Python task that the stub
agent plays does not run, so it logs nothing.

### Checking and testing

`contraagent check` builds the flow as a run would, launches nothing, and reports every
problem with its file and line, the topic that explains it among them. A stub run
(`contraagent run --stub`) runs the whole flow on the examples of the output models, and
`contraagent.testing.StubAgent` runs it in pytest with scripted replies. Neither spends
anything. [Checking and testing](testing.md) explains each of them.

## Special cases

The sections of this part each explain one case that a flow meets only sometimes. Read the
one the flow needs:

- [Rows, questions, notices and answers](#rows-questions-notices-and-answers): a running task
  and flow code exchange rows, questions, notices and answers.
- [Choosing by arrival order](#choosing-by-arrival-order): a flow decides by which item came
  first, as in a race or a quorum.
- [Time boxes](#a-deadline-over-part-of-a-flow-time-boxes): a deadline over part of a flow,
  and the clean-up after the run's deadline.
- [Cancelling a task](#cancelling-a-task): a task whose output the flow no longer needs.
- [Checkpoints](#checkpoints): a Python task that must not do a piece of its work twice.
- [Claims](#claims-one-task-at-a-time-on-a-name) and
  [services](#services-a-server-that-the-tasks-of-a-claim-share): one task at a time on a
  name, and a server that the tasks of a claim share.

The sections after them explain the rest: large inputs, files a task changes, a working
directory of a task's own, a task that finds something missing, a loop that stops when it
stops improving, hooks around each attempt, and the engine underneath `Pipeline`.

### Rows, questions, notices and answers

A running task and flow code exchange four things while the task runs. They differ by their
direction, and by whether a question waits for a reply:

| Direction | No reply | A question and its reply |
|---|---|---|
| From the task to flow code | a row: `emits=`, the `emit` tool, `contraagent.emit` | a question: `asks=` and `answers=`, the `ask` tool |
| To the task, from flow code or a person | a notice: `pending.notify`, `contraagent notice send` | an answer: `ask.answer` |

Flow code reads the rows and the questions of a task with `async for item in pending`, answers
a question with `ask.answer(value)`, and sends a notice with `pending.notify(text)`. All four
belong to a life of the task: the task in one invocation of the run. A life begins as the
invocation first queues the task, and ends as the task ends, as it is deferred, or as it is
cancelled while it runs. A resume begins with every life ended. One life holds every hop and
every attempt of the task in the invocation, so a later attempt goes on from what the earlier
ones sent and were sent.

#### Rows and questions a task sends

A kind emits rows when its declaration gives `emits=Model` (`agent_task(emits=)`,
`@python_task(emits=)`). A row is an instance of the model, final once emitted, and numbered
from 0 in its life in the order emitted. The rows are neither the output nor rows of the output
(`Rows`): the output comes through `await` of the task, as for any task. In the example, a
survey emits each finding as it has it:

::code{file="examples/emitted/flow.py" from="class Finding(BaseModel):" to="class Coverage(BaseModel):"}

::code{file="examples/emitted/flow.py" from="survey = agent_task(" to="verify = agent_task("}

An agent task emits each row through the `emit` tool of contraagent's own MCP server, which
checks the row against the model and refuses one that does not pass, saying what is wrong, so
that the agent corrects it and emits it again. A Python task calls `contraagent.emit(row)`,
which checks the row the same way, raises pydantic's `ValidationError` for one that does not
pass, and returns its number.

An agent task asks flow code a question when flow code must do something before the task can
go on: a review that may not run commands needs the tests run, or an agent needs an analysis
that only another kind may make. Flow code reads the question as it comes, does the work, in a
Python task or in another agent task, and sends the answer. Work that can go on without an
answer needs no question: the task emits a row and goes on, and flow code sends it a notice
once it knows more. A kind asks questions when its declaration gives two pydantic models,
`agent_task(asks=Question, answers=Answer)`. A question is an instance of the first, and an
answer that has a value an instance of the second; each model has fields, since each is one
JSON object. The coding agent asks through the `ask` tool of the same MCP server, whose
arguments are the question's fields, checked against the `asks` model as `emit` checks a row.
A question is numbered from 0 in its life, apart from the rows. In the example, a review that
runs no command asks flow code to run the tests it names:

::code{file="examples/ask/flow.py" from="class RunTests(BaseModel):" to="class Review(BaseModel):"}

::code{file="examples/ask/flow.py" from="review = agent_task(" to="#: The command that runs tests"}

Define each model at the top level of an importable module, as an output model: `contraagent
check` reports a model that it cannot import. The schemas of the models are part of the kind's
digest. The prompt of each launch tells the agent how to emit a row and how to ask, when, and
what a refusal means, and the call file holds the JSON Schemas (`emits`, `asks`), so the
instructions or the role say only what a row or a question is. A role that names its tools
(`tools:`) names `mcp__contraagent__emit` or `mcp__contraagent__ask` among them, and a light
launch (`tools=()`) has no MCP server, so it can neither emit nor ask: `agent_task` refuses
either where it is declared (`PluginError`, `TypeError`), as it refuses one of the two models
of a question without the other, and `contraagent check` reports it. Every coding agent runs
the server and its tools; [Coding agents](agents.md#what-each-one-does) says how each one
allows them. [Testing](testing.md#test-the-stub-agent) shows how a test makes the stub agent
emit rows and ask questions.

#### Reading rows and questions in flow code

In an async flow, `async for item in pending` gives each row the task emits and each question
it asks, once, in the order the task sent them, from the first. A row is an instance of the
kind's `emits` model. A question is an `Ask`: `ask.question` is the question, an instance of
the kind's `asks` model, `ask.number` its number, and `ask.key` the task's key. The iteration
ends once the task's result is given, whatever the task ended with, and `await pending` then
gives the output or raises `TaskFailed`. The rows of a task that failed stay emitted, and the
flow may use them. A task whose kind declares neither `emits` nor `asks` has nothing to read:
`async for` over it raises `TypeError`, and flow code awaits it.

Each `async for` reads every item from the first, whatever another one read, and queues the
task, as an await does. It is read in the flow call that began it: one in another flow call
raises `RuntimeError` there, so a child flow call that needs the rows begins its own. A task
created from a row is best given the row's own name as its unit (`verify(finding.id, ...)`),
so that its key does not depend on the order in which rows came.

An `async for` is open until it ended or its flow call ended. While it is open, it is a wait
for the task, so a task called with `.options(cancel_unawaited=True)` is not cancelled, and
the task's questions wait for an answer. A `break` leaves it open and cancels nothing: the task
runs to its end. To stop a task whose rows the flow no longer needs, flow code cancels it,
`pending.cancel(reason)`, or reads it through `async with contraagent.arrivals(pending)`, whose
end cancels a task called with `cancel_unawaited=True` that no flow call waits for any more.
Here the flow verifies the first findings while the survey goes on, and cancels the survey once
it has enough:

::code{file="examples/emitted/flow.py" from="async def audit(" to="async def check("}

The verify tasks it created run to their end, as any task does that the flow called. A
running agent task that is cancelled has its launch stopped, and a running Python task runs
to its end, as [Cancelling a task](#cancelling-a-task) says.

The run's queue looks for new rows and questions at each pass of its loop, once a second at
least while a task runs, and gives them to the flow before the results that came with them. A
task that waits for its retry does not run, so its rows wait too: they come once it runs
again, or with its result. A row or a question reaches the flow call that reads it as a result
does: what the flow call creates after it is created from the task's key. A log that the queue
cannot read is a warning line and a count in `RunReport.summary["record_failures"]`, and the
queue reads it again at its next pass.

The rows and the questions of one task come in their order in every run. Nothing orders them
against the items or the results of other tasks: a resume gives the items of a task it skips
one after another, immediately before the task's result, where the first run gave them as the
task worked, between the items and the results of the tasks that ran meanwhile. So flow code
that reads one task with `async for` decides from its items in their order, as `audit` does,
and from the results it awaits. A flow that decides by which came first, an item of one task
or one of another, or an item or another task's result, reads them through
`contraagent.arrivals`, which records [the arrival order](#choosing-by-arrival-order) for a
resume. `asyncio.wait`, `asyncio.as_completed`, a count of verdicts that several flow calls
share, and a `break` once another task finished take another path on a resume, and create
other tasks.

#### Answering a question

`ask.answer(value)` sends the answer, an instance of the kind's `answers` model, and returns
nothing. It does not wait: it appends the answer to the task's notices log, which lets the task
run again when it waits for that answer, and returns. A session of the life that asked is
handed the answer as it asks for it. Flow code answers each question once. A second answer
raises `RuntimeError`, as does an answer to a question that the run answered already with no
value. A value that is not an instance of the `answers` model raises `TypeError`. When the
notices log cannot be written, as on a full disk, `ask.answer` raises `OSError` and changes
nothing: the question has no answer, and flow code may answer it again. Here flow code runs the
tests that each question of the review names in a Python task, whose output is the answer:

::code{file="examples/ask/flow.py" from="#: The command that runs tests" to="async def review_all("}

The review waits, holding no slot, while `run_tests` runs. `review_all` reviews several
changes at once, each in a flow call of its own, which calls its review and reads it.

A question waits for an answer only while a flow call reads its task: an open `async for` over
the task's `Pending`, or an open `Arrivals` with that `Pending` as a source. A question that
comes while none is open is answered at once, with no value, so that a flow that does not read
a task never keeps the task waiting; the task's notices log records the answer as `no_reader`.
Begin the `async for` in the flow call that calls the task, before that flow call awaits
anything, as `review_change` does. The run lets flow code go on until every flow call waits
before its queue starts the tasks that the code created, so the reading is then open before
the task can ask its first question. One begun later still gives the questions that came
before it, but those have their answer with no value already, and an answer to one of them
raises `RuntimeError`. When flow code reads the task but does not answer, the run answers with
no value once nothing else would, as [Questions nothing else
answers](#questions-nothing-else-answers) says. An answer with no value is given to the task as
any answer is, and the task goes on without what it asked for.

#### The ask tool and answer rounds

The `ask` tool returns at once and never waits. When the task's notices log holds the answer to
the question, the tool returns it: the answer's JSON, said to be flow code's answer to the
question of that number. For an answer with no value, it says that the question has no answer
and that the agent goes on without one. When the log holds no answer yet, the tool says that
flow code answers it later, that the agent ends its turn now, and that it calls `ask` again with
the same question once its session resumes. The prompt of the task says the same. A stop hook
that checks the output lets the agent end its turn while the task's life holds a question whose
answer no session was handed: the output is checked once a session ends its work.

Once the answer comes, the run resumes the same session on the same route in an **answer
round**. Its prompt says, in one sentence, that flow code answered the question of that number,
and that `ask` with the same question reads it. An answer round is a round of the attempt, as a
correction round and a continuation round are: the corrections that the attempt may still make
(`max_corrections`), its continuation rounds, its spend and its tokens go on counted with those
before it, and the journal row of the attempt counts it in `rounds` and in `answer_rounds`.

The answer round is a round of the attempt's walk of its [failover chain](routing.md), on the
hop that its session ran on. Before it launches, it asks what every round asks. When the
task's spend cap or the run spend cap leaves no room, the attempt ends with the stop `budget`:
its result is that of the launch that asked, with the hops and the cost of the attempt, and its
reason names the cap. When the credential of the hop rests now, the hop is passed over, and the
attempt goes on in a fresh session on the next hop. When every hop rests, the task is deferred,
as a task is that launches nothing. A 429 of the answer round and its success reach the kind's
breaker, and an answer round that fails moves the task to the next hop, as a launch of any hop
does; the task's retries apply after the last hop. On a hop whose credential is a pool, the
answer round is a round of the member its session ran on: a 429 cools that member down, and a
refused credential rests it, as in any round of the hop, and the attempt goes on in a fresh
session on the pool's next member before the hop counts as rate limited.

A resumed session reads its whole conversation again. Each answer round therefore costs the
input tokens of the conversation so far, a large part of them at the price of cached input on
an agent that caches it. A task that asks several questions one at a time pays this once for
each answer round; a task that asks every question it has before it ends its turn pays it once,
since the tool records each question and the agent may ask the next one before it ends its turn.

When the session cannot go on, as when its agent cannot resume it or its credential rests
now, the attempt goes on in a fresh session, as a fresh hop does. Its prompt tells it the rows
of the task's life, the questions it asked and the answers handed to them, so that it does none
of that again, and it asks again, with the same JSON, the question that the task waited for,
and reads the answer. Every coding agent that contraagent runs resumes a session, as [Coding
agents](agents.md) says, so this happens only when the agent reported no session or the
session cannot be found again. A fresh hop or a fresh attempt is told the same.

#### Waiting for an answer

A task does not keep its place among the running tasks while it waits for an answer. When its
agent ends its turn while the task's current life holds a question whose answer no session was
handed, the run of the task ends with the stop `asked`. It does not matter which session asked
the question: a fresh session may ask again the question of an earlier one. The answer may be
in the task's notices log already, sent after the `ask` tool told the agent to end its turn, and
the queue then starts the task again at once. The attempt does not wait again for a question
whose answer round it gave: when the agent of that round does not read the answer, its output is
checked as the round ends. This ends neither the task nor its attempt:
the run writes no journal row for it, and the queue puts the task back at the head of the queue,
marked as waiting for the answer to that question (`TaskResult.question` holds its number).
While the mark holds, the queue does not start the task, and nothing of it runs. The task holds
no slot, no place under its kind's cap and no part of the run spend cap, so other tasks start in
its place, such as the task that does the work of the answer.

The task still keeps what only its attempt may hold, for its attempt goes on. Each name it
claims stays held, so a task that claims the same name waits for room as it would wait while the
task runs. The files of its `changes` stay its own: a task whose `changes` may cover the same
files does not start until the attempt ends, so each file is attributed to the attempt that
changed it, as [Files a task changes](#files-a-task-changes) says. The work of the answer should
therefore claim no name and change no file of the task that asks. When it does, it can start
only after the attempt ends, so the run answers the question with no value, as [Questions
nothing else answers](#questions-nothing-else-answers) says, and the work starts once the task
that asked ended.

The answer removes the mark. As the run appends an answer to that question to the task's
notices log, flow code's or one with no value, the queue starts the task again once a slot is
free and its kind's cap has room, and its attempt goes on in an answer round: the queue counts
no new attempt, the progress log says `[continued]`, and the task's spend and its life
go on as they were. A time box, a rest of a route and the
run spend cap decide whether an attempt may begin, so none of them stops a task that waits: its
time box may close and the run may spend its run spend cap while it waits, and the queue still
starts it again once the answer came. Its answer round launches only while the task's spend cap
and the run spend cap leave room, and only on a credential that does not rest, as any round of
its walk does. The session that waited is kept on its coding agent while the task waits, and
discarded once the task ends, or once the run ends while the task still waits. A
question equal to one that its life asked before is that question, so the task that asks it
again finds the answer. A task that waits for an answer and then waits again for the next
question gives up its place each time.

A cancel of a task that waits for an answer, `cancel_unawaited=True` and no flow call waiting for it
any longer, ends its attempt at once. No round of it launches, and its session is discarded. Its
result has the stop `cancelled`, and its journal row holds the launches that ran before the
question. The files it created under its `changes` patterns are removed, as those of any failed
attempt are. A cancel that comes as a running task ends its turn on a question ends the attempt in
the same way.

An invocation of the run that ends while a task waits, as on Ctrl-C, leaves no result of the
task: its in-flight marker stays and the journal holds no row of it, so a resume runs the task
again, as it runs every task that has no row of a finished attempt.

#### Questions nothing else answers

A flow call can wait for a task while that task waits for the answer that the same flow call
would send: it awaits the task before it reads it, or the work of the answer needs a task that
waits too, or a name or a file that the waiting task holds. Neither wait would end. The run
therefore answers such questions itself. When no flow code is ready to run, no row, question or
result is still to reach flow code, no task runs, no task waits for its retry, and each queued
task waits for an answer, waits for a task that it comes after, or is kept from starting only by
the claims and the files that the waiting tasks hold, or by the starvation guard (`overdue_s`)
for such a task, one of them for an answer, the run answers the question that each waiting task
waits for, with no value, in the order of the queue; the task's notices log records it as
`no_answer`. The tasks then go on to their results, the tasks they kept from starting start once
they ended, and the flow calls that wait for them get them. An answer with no value that cannot
be written, as on a full disk, `no_reader` or `no_answer`, changes nothing: its task still
waits, and the run answers it again later. A flow call that still waits after that, for what can
never come, is closed as [Flows that depend on results](#flows-that-depend-on-results) says.

While another task runs, waits for its retry or can start, the run answers nothing so, for that
task's result may let flow code go on. A flow call that waits for the task it must answer then
waits as long as the other tasks run. Flow code that wants the work done reads the task with
`async for` in the flow call that calls it, and awaits the task once that reading ends, as
`review_change` does.

#### Notices

A notice is text sent to a task of a run while the task is queued or runs, which its coding
agent is handed at its next turn, and a Python task as it next reads them. A person who watches
the run, or a program, sends one with `contraagent notice send RUN_DIR KEY TEXT` on the host
the run runs on, where `KEY` is the task's key as the run's plan names it and a `TEXT` of
`-` is read from stdin. The command prints the notice's number. It refuses a task the plan
does not name, and one that has ended. Flow code sends one with `pending.notify(text)`, as
[Notices from flow code](#notices-from-flow-code) says.

Each session of the task's coding agent is handed every notice once, in the order they were
sent. A session is the first round of a hop with the rounds that resume it; a fresh hop or a
fresh attempt is a new session, and it is handed the notices sent so far after its prompt. A
notice sent while the agent works reaches its model at the model's next call: after the tool
calls of the turn it arrived in, or, when the agent was about to stop, before it stops, and
the agent goes on working. A tool call that runs for a long time holds a notice back until
it ends. A later round of a session (a correction or a continuation) is handed the notices
it was not handed yet before its prompt. A light launch (`tools=()`) loads no hook, so it is
handed only the notices sent before it starts. Once a life ended, no notice is sent or handed
in it.

Each coding agent is handed a notice in [a way of its own](agents.md#what-each-one-does),
never in a tool's output, where a model can take it for the content of a file. A notice that
keeps an agent working is no correction: it does not count against `max_corrections`. A model
does not follow an instruction it finds in a tool's output, so the prompt of each session
says that notices may come and what line begins them: a line with a mark of the session's
own, which no file or tool output can know. Write a notice as a plain statement of what
changed or what is wanted. A notice counts as handed once a hook of the coding agent took it;
whether the model followed it, the records do not say.

#### Notices from flow code

Flow code sends a task a notice with `pending.notify(text)`, as it reads the task's rows or
any time after the task call. The task's sessions are handed it as a person's notice, and a
Python task's function as it next reads its notices. `notify` returns at once a `SentNotice`;
a text that is empty raises `TypeError`. Here each finding of the survey is verified in a flow
call of its own, and the survey, which still runs, is told of each one that is not real:

::code{file="examples/emitted/flow.py" from="async def check("}

`await sent` gives what became of the notice. It is `handed` once a session of the task took
it, and `untaken` once the task's life ended before any session took it. A notice that was
refused as it was sent gives the reason: `ended` when the task's life had ended, `full` when
the life holds `max_notices` notices already, `long` when the text is longer than
`max_notice_length` characters, and `reused` when its id took effect in the life with another
text. A refusal raises nothing. The outcome is decided once and does not change after. It is
decided as the task ends at the latest, before the task's result is given, so a flow call that
awaits it waits for the task, as an await of the task does. A hook of the task hands a notice in
another process, so the run learns of a handing as it reads the task's notices log, at each pass
of its queue. A `SentNotice` is also a source of an `Arrivals`, as [Choosing by arrival
order](#choosing-by-arrival-order) says.

Every notice of flow code has an id, which makes it take effect once in a life of the task. By
default the id is the notice's position: the flow call that sent it and its number among that
flow call's notices to the task, from 0. `pending.notify(text, id="...")` gives it a name in its
place, as `check` names each notice by its finding, so that the survey is told of a finding once
in its life, whichever flow call sends it. A second notice of the same id and the same text adds
nothing to the log and gives the outcome of the first. A notice of the same id with another text
is refused (`reused`) and recorded. A position needs no name for a resume: flow code that runs
again sends its notices again in the same order, so each has its position again, as [Lives across attempts and
resumes](#lives-across-attempts-and-resumes) says.

A notice that flow code sends before the task starts in the run's invocation is held by the
run. The run writes the held notices as the task starts, in the order sent, so that its first
session is handed them with its prompt. A task that ends before it starts, as one a resume
skips, one cancelled while queued or one deferred, refuses them (`ended`). A notice that cannot
be written, as on a full disk, raises `OSError` from `notify`: nothing was sent, and flow code
may send it again.

#### A Python task that reads its notices

A Python task reads the notices sent to it with `contraagent.notices()`, which gives each
notice's text once, in the order sent: those sent before it asks first, then each one as it
comes. The iteration ends once the task's life ends: when the task is cancelled while it runs,
or when the run is stopped, by one Ctrl-C too. Outside a Python task of a run it raises
`NoCurrentRun`.

A Python task that turns each notice into a row (`contraagent.emit`) is how input from outside
the run reaches a flow, while the run goes on. A person sends `contraagent notice send RUN_DIR
python:<kind> TEXT` (the key of a Python task with no unit), and the flow reads the rows with
`async for`, and cancels the task with `pending.cancel(reason)` once it has what it needs: its
iteration of notices ends, its function returns, and the task keeps its result. Here a person
approves or rejects the release note of each unit:

::code{file="examples/inbox/flow.py" from="@python_task(emits=Decision)" to="async def release("}

::code{file="examples/inbox/flow.py" from="async def release("}

The run waits for such a task while it reads its notices, so a flow that does not cancel it
keeps the run going until the run is stopped. In a [stub run](testing.md) the task is played,
so it reads no notices and ends at once, unless `--execute` names its kind. On a resume that
runs the task again, it reads the person's notices again from the first, and emits the same
rows in the same order; one that skips it gives the flow the rows it emitted.

#### The caps

Three keys of the config cap what a task sends and is sent in one life. The kind's task table
gives them (`[tasks.<kind>]`, for an agent task over its declaration's `table=`), or
`[defaults]` for every kind without its own. A Python task's kind reads them from its task
table too.

| Key | What it caps in one life of a task | When no table gives it |
|---|---|---|
| `max_emitted` | the rows and the questions the task sends, of all its hops and attempts together | no cap |
| `max_notices` | the notices the task holds, of flow code and of a person together | 100 |
| `max_notice_length` | the characters of one notice | 4000 |

Past `max_emitted`, the `emit` tool refuses a row and the `ask` tool a question, and each tells
the agent to send no more, so that it goes on to its output. `contraagent.emit` raises
`EmitRefused` (`reason` `full`), which fails the task unless the function catches it. A row
emitted once the task's life ended is refused the same way (`ended`). A question with the same
JSON as one that the life asked before, in the same session or in an earlier one, is no new
question: nothing is recorded again, and the agent is given the answer to the first, when it
has one. With no cap, a task may emit rows and ask questions for as long as it runs, so the
work that flow code does for them has no bound. The tasks that flow code creates for them are
tasks of the run as any other, so a [run spend cap](routing.md#budgets) bounds their cost with
the rest of the run. `agent_task` raises `TypeError` for a `max_emitted` in the `table=` of a
kind that neither emits nor asks, and `contraagent check` warns of one in its task table.

A notice of flow code is refused once the life holds `max_notices` notices (`full`), and when
its text is longer than `max_notice_length` characters (`long`). A person's notice is never
capped, and an answer is under no cap of the notices: `max_emitted` bounds the questions. The
task's notices log records a refused notice with why, and, of a text longer than
`max_notice_length`, its first `max_notice_length` characters and its whole length, since every
hook of the task reads the log.

#### Lives across attempts and resumes

The rows of a life stay emitted across the hops and attempts of the task, so a later one goes
on from them:

- A fresh hop or attempt of an agent task is a new session of its coding agent, and it is told
  the rows of its life emitted before it, after its prompt, so that it does not emit them
  again. It is told the latest rows that fit in 16,000 characters; when some do not fit, it
  is told how many rows the life holds and that all of them are in the log the call file
  names (`emits.log`), which the agent reads. It is told the questions of its life and the
  answers handed to them too, and handed the notices of its life.
- A Python task reads them with `contraagent.emitted()`: the rows of its life emitted so far,
  in their order, each an instance of its model. An attempt that `retry_on` gave the task
  emits only the rows that are not among them. Outside a Python task of a run it raises
  `NoCurrentRun`.

Here a Python task fetches a project's issues a page at a time and emits each page. A fresh
attempt after a dropped connection fetches only the pages after those it reads back, and
the flow summarizes each page as it comes:

::code{file="examples/pages/flow.py" from="@python_task(emits=Page" to="summarize = agent_task("}

::code{file="examples/pages/flow.py" from="async def triage("}

Of a kind that emits rows or asks questions, the emitted rows log begins the task's life as the
task first starts in the invocation, and ends it, with the number of its rows, as the task ends
or is deferred, before its result reaches the flow. A task whose life cannot begin there, as
when the log cannot be written, does not start: it ends with stop `launch_failed`.

A life ends with its invocation, so a resume begins with every life ended. A finished task's
result is final: a resume skips the task whatever notices and answers it was sent, by flow code
or by a person. They are part of its record, in its notices log, and the fingerprint the resume
compares holds what the task was given as it started, not what it was sent while it ran. The
resume gives flow code the task's recorded rows and questions, in the order the task sent them,
before its result, and a task created from each of them with the same params is skipped in
turn, by its fingerprint, as `run_tests` is. A run that resumes from another does the same,
as [Resuming from another run](#resuming-from-another-run) says.

The skipped task's life ended, so flow code's answers to its questions are refused (`ended`) and
recorded with the number of their question; `ask.answer` raises nothing for a refused answer. An
answer to a task that ended in this invocation of the run is refused and recorded the same way.
Flow code's notices to it are matched against its recorded life, the one the task's journal row
names (`life`): a notice whose id that life holds, with the same text, adds nothing and gives
the outcome that life gave it; one of that id with another text is refused `reused`, and any
other `ended`; a refused notice is recorded and given no number. Flow code that sends its
notices again in the same order gives each its position again, so flow code that decides by the
outcome of a notice takes on a resume the path it took. The journal row also says whether flow
code sent the life a notice (`notified`), which the monitor shows.

A task that a resume runs again begins a new life. Its sessions are handed every notice a
person sent the task before, in the order sent, and no notice of flow code from an earlier
life: the flow code that runs again sends its own, and each is a new notice of the new life.
It asks its questions anew, and flow code answers them anew. It goes on from the rows of its
last life, as the next paragraph says. A resume runs a task again whose recorded rows have no end,
as when the run ended before it wrote the end of them: it would not know how many rows to give.
[Cancelling a task](#cancelling-a-task) says what a resume does with a task that flow code
cancelled.

A task that a resume runs again goes on from the rows of its last life (`on_resume="keep"`, the
default), as a fresh attempt does in one invocation, however that life ended: cut by the end of
the run, failed, cancelled or deferred. As the task first starts in the invocation, when its
fingerprint is the one that life began with, its new life begins with a copy of each of that
life's rows, in their order, with their numbers, up to `max_emitted`. Its session is
told them, and `contraagent.emitted()` gives them, so the task emits only the rows after them,
and the fetcher above fetches only the pages after those. The flow is given the copies again
from the first row, so a task created from each of them with the same params is skipped, and an
`Arrivals` takes each at the place its record names. In `emitted/<key>.jsonl` a copy names the
life it came from (`from`), and the monitor marks it as a carried row. Questions are not copied:
a session that still needs an answer asks again.

A kind declared `on_resume="start_over"` (`agent_task`, `@python_task`) copies no rows. Its task
starts over in a life with no rows, and the flow gets none of the rows of the life before it.
Declare it for a kind whose later rows correct or rank the earlier ones, so that a row emitted
before the cut holds only while the task does not go on. A kind with `changes` starts over in the
same way, as its rows may rest on files the cut attempt left, and so does a kind declared
`on_resume="run_again"`. A task whose fingerprint changed starts over too: its rows came of other
work.

#### The records

The run directory holds each task's rows and questions in `emitted/<key>.jsonl`: each row with
its life, its number, the attempt and the session that emitted it, and its JSON, and each
question as an `asked` row with the same, numbered apart. The log marks where each life began
and where it ended. Each task's notices are in `notices/<key>.jsonl`: each notice, one of flow
code with its id, each refused notice of flow code, and each time a session was handed some,
with the session and the point (`start`, `resume`, `turn`, `final` or `read`). An answer is a
notice of flow code in that log whose `answers` names its question by its life and number, and
whose text is the answer's JSON, or `no_reader` or `no_answer` for an answer with no value. No
hook hands an answer: it is handed only to a session of the life that asked, as that session
asks for the answer to the question of that life and number, so an answer of an earlier
invocation that the log still holds never reaches a later question of the same number. The log
records each handing as an `answered` row, with the number of the notice and the session.
`emitted.schema.json` and `notices.schema.json` describe the lines, and
[Compatibility](compatibility.md#run-formats-and-schemas) lists the schemas.

The monitor shows them on the task's page, as they come while the run is live, each notice
with who sent it and where it was handed or why it was not sent, and a relay ships them to a
hub with the run's other logs. A recording keeps the rows and the questions each attempt sent,
and a replay sends them again, in their order, as it plays the attempt, so the flow gets them
as in the run that was recorded.

### Choosing by arrival order

`contraagent.arrivals(*sources)` reads the rows, the questions and the results of several
tasks, the outcomes of notices and the deadlines of time boxes in the order they reach the flow
call: their arrival order. `async for source, item in arrived` gives each item of each source
once:

| Source | Its items |
|---|---|
| a `Pending` | its task's rows (`item` is the row) and questions (`item` is the `Ask`), in the order the task sent them, then its result: `item` is the `Pending` itself, done, so `item is source`, and `await item` gives its output at once, or raises `TaskFailed` or `TaskDeferred` |
| a `SentNotice` (`pending.notify(text)`) | the notice's outcome, once: `item` is the `SentNotice` itself, and `await item` gives the outcome at once |
| a `TimeBox` (`contraagent.time_box()`) | its deadline, once it passed: `item` is the `TimeBox` itself, as [Deadlines](#deadlines) says |

A `Pending` is a wait for its task until its result was given, and the task is queued when it is
not, as an await queues it. While the `Arrivals` is open, it reads the task's questions, which
wait for an answer, as [Answering a question](#answering-a-question) says. A `SentNotice` queues
nothing. `arrived.add(source)` adds a source while the `Arrivals` is open, so that the work an
item calls for comes in the same order. The iteration ends once every source ended: each
`Pending` gave its result, each `SentNotice` its outcome, and each `TimeBox` its deadline.

Two uses need the order. A race starts the same work in several ways at once, takes the first
that ends ok, and cancels the others. Here two attempts at one fix each work in a git worktree
of their own:

::code{file="examples/race/flow.py" from="def tree_of(" to="class Fix("}

::code{file="examples/race/flow.py" from="attempt = agent_task(" to="review = agent_task("}

::code{file="examples/race/flow.py" from="async def fastest("}

The kind of the attempts declares `changes`, and two tasks whose `changes` patterns may cover
one file [never run at once](#files-a-task-changes): in one working directory the attempts
would run one after the other, and not race. In two worktrees their patterns cover different
files, so they run together.

A quorum stops once enough verified items came from several tasks. Here surveys emit
findings, a verify task of each finding joins the same `Arrivals`, and the flow stops once
`enough` verdicts say real. A survey's own result comes after its rows, as the item that is its
`Pending`, and the flow passes over it:

::code{file="examples/quorum/flow.py" from="async def quorum("}

`async with` closes the `Arrivals` where the block ends, and `await arrived.aclose()` closes it
at once. Closing it before its end cancels the task of each `Pending` whose result it did not
give, when that task was called with `.options(cancel_unawaited=True)` and no flow call waits
for it any more. An `Arrivals` that a `break` leaves open, outside `async with`, closes as its
flow call ends, and cancels nothing by itself.

The `Arrivals` is read in the flow call that created it: a read in another flow call raises
`RuntimeError`. `contraagent.arrivals` raises `TypeError` for a value that is none of the three
sources, before anything changes. A source it cannot take raises `ValueError` at
`contraagent.arrivals` or `add`: a second `Pending` of one task, a second `SentNotice` of one
notice, a `TimeBox` it has already, or a box that `async with` did not enter yet. `add` raises
`RuntimeError` once the `Arrivals` ended or was closed.

#### Deadlines

A time box is a source whose one item arrives once its deadline passed, and arrives once
([time boxes](#a-deadline-over-part-of-a-flow-time-boxes)). The source and the item are both the
`TimeBox`, and `box.deadline` is its deadline, in UTC. A box is a source once `async with`
entered it, which fixed its deadline; the run's box, `contraagent.time_box()` at the top level, is
one from the start. A box is of no task: it queues nothing, and closing the `Arrivals` cancels
nothing for it. A flow call that waits only for a box is not closed as one that waits for what
can never come: the run reads the clock, and the box arrives within a moment of its deadline. The
run's own deadline bounds that wait: once nothing else is left, the run waits for flow code only
until its grace window ends.

The run's box arrives once the run's deadline in the invocation passed. As a source, it is a box
of the flow call that took it, numbered among the boxes of that flow call, and it arrives at its
recorded place while an `Arrivals` follows its record. The run writes no row of its deadline, for
that is the run's deadline of each invocation, as `deadline_from` fixes it.

A flow that waits for a task for a limited time reads the task and a box through one
`Arrivals`, and cancels the task when the box arrives first:

::code{file="examples/deadline/flow.py" from="async def review_in_time("}

The review is created before the block, so the box does not hold it: the box is only the time to
wait. The flow decides by a time only through a box, never by reading a clock: the run records
the box's deadline and the place where it arrived, so a resume takes the same path, and does not
start the cancelled review again.

#### The record of an arrival order

The run records the arrival order of each `Arrivals` in `arrivals.jsonl`, by the id of its
flow call and its number among the `Arrivals` that flow call created. Each line holds an item
at its place: the task's key, the row's number, the result, the outcome of a notice, a question or
a box's deadline, and the attempt the result is of (the `attempt_id` of the attempt's journal row), the
life of the task the row or the question is in, the number of the notice in the
task's notices log or the refusal it got as it was sent, or the box's number. It is on disk
before the item reaches the flow code. A resume reads the log once as
it starts, and gives each `Arrivals` of the same flow call and number its record.

The `Arrivals` follows the record while the recorded items come from tasks the resume skips,
each of the attempt or the life the record names, or are rows that a task that runs again
[copied](#lives-across-attempts-and-resumes) from the life the record names. It gives the
recorded item at each place, and waits for
it while its task is still to give it, whatever order the tasks end in on the resume. Each item the flow code is given while the
`Arrivals` follows the record is the item of the same attempt, or of the same life, as the one it
was given before, so the flow code takes the same path. An outcome comes from the
record once the run gave it and the notice has the number or the refusal the record names: a
notice that flow code sends again to a task the resume skips, with the id and the text its
recorded life holds, is the recorded notice, whose outcome does not change, and a refusal is the
outcome itself. The run knows a
refusal as soon as the notice gets it, so the outcome of a notice refused as the record names
comes at its recorded place then, whatever order the other items arrive in on the resume.

A box is named by the id of the flow call that entered it and its number among the boxes of that
flow call, from 0. While the `Arrivals` follows its record, the box arrives at its recorded place,
whether its deadline passed or not. Past that place, it arrives once its deadline passed: under
`deadline_from = "run"` or `"chain"` the deadline the run recorded, at once on a resume after
that time; under `"invocation"` the deadline the resume fixed anew. A `deadlines.jsonl` that
cannot be read stops a resume that reads it, as its boxes would pass at another time.

From the first recorded item that cannot come so, the `Arrivals` chooses anew in the order the
items arrive on the resume, and records each item from that place. An item cannot come from the
record when its task runs again, since what the task emits is then new, but for a row it
copied from the life the record names, a copy of the recorded row; when it is a row past
those the skipped attempt emitted; when the task the resume skips gives another attempt, or
another life, than the one the record names, as when a later invocation ran it again; or when
the flow code did not add its source by then. An outcome cannot come from the record once the
run gave it with another number or another refusal than the record names: a notice whose id
the skipped task's recorded life does not hold is refused `ended`, so its outcome comes from the
record only when the record names that refusal. A notice to a task that runs again that is not
refused gets a new number, in the task's new life. An `Arrivals` that waits for a recorded item of a task that runs again goes
on as soon as the task starts. In the
race, the attempt that won is skipped, and the resume takes it again; the attempt that lost was
cancelled, and the resume does not start it. In the quorum, a survey cancelled before its end
is not started again: the resume gives the rows it emitted, then its cancel, and follows the record.

A row that cannot be written, as on a full disk, is a warning line and a count in
`RunReport.summary["record_failures"]`, and the item is given all the same; the run writes no
later row of that `Arrivals` in the invocation. The record the next resume reads then gives the
items this invocation gave up to that place, and nothing past it, so the resume follows it up to
that place and chooses anew from there; only when the lost row was the first row the invocation
wrote of that `Arrivals` is the record the one the invocation was given. A line of the log that
does not read ends the record at its place in the same way. A log that cannot be read at all is
said and counted the same way, and the run goes on with no record, so each `Arrivals` chooses in
the order the items arrive. A run that resumes from another copies its `arrivals.jsonl`, and its
`deadlines.jsonl` under `deadline_from = "chain"`, and follows them.

#### Flow code over an arrival order

Flow code that reads through an `Arrivals` must be correct for any arrival order. The record
only lets a resume take the path the run took; a resume that chooses anew takes another path,
which is one the run could have taken too. Two rules make the record useful:

- Given the same items, the flow code adds the same sources in the same order, at the same
  items. It decides from the items, never from a clock, a file or the state of another flow
  call, as all [flow code keeps to](#what-flow-code-keeps-to): a time it waits for is a time box, whose arrival is an item too. An `Arrivals` that its own flow call reads, and whose sources are added as its items
  come, keeps to this.
- What the flow code decides from the order goes into the params of the tasks it creates, as
  `fastest` gives the winning patch to `review`. A task whose params changed runs again on a
  resume.

The monitor shows the arrival orders of each flow call: the items in order, each task with its
emitted row or its result, and the first item a resume chose anew.
`arrivals.schema.json` describes the lines of `arrivals.jsonl`, `deadlines.schema.json` those of
`deadlines.jsonl`, and [Compatibility](compatibility.md#run-formats-and-schemas) lists the schemas.

### A deadline over part of a flow: time boxes

A **time box** puts a deadline over a block of flow code. Enter it with `async with`:

::code{file="examples/converge/flow.py" from="    async with contraagent.time_box(seconds) as box:" to="    contraagent.save("}

The deadline is an instant by the wall clock, fixed once, as the block enters the box:
`seconds` from then. Every task created in the block, and in the flow calls that the block
starts, is held to the box: it does not launch past the deadline, and flow code that awaits
it receives `TaskDeferred`, whose `cause.time_box` names the box. A task that runs at the
deadline goes on to its end. A task created before the block, or after it, is not held to
the box.

The box catches the `TaskDeferred` of a task that it deferred itself. The block
ends there with no exception, and `box.expired` is true after it. So a loop written in the
block ends at the deadline, and the code after the block reads `box.expired` to know why it
ended. Every other exception passes the box: a deferral by another box or by the run's
deadline, one for a resting credential or for the run spend cap, and the `TaskDeferred` of a
task that the block created and the code awaits after the block. The deferral stays in
`deferred.jsonl`, and the monitor shows the box as expired, though no exception reached the
flow. When one part of a flow must end in time, and the steps after it must run however it
went, put that part in a box and write those steps after the block: the box's deadline does
not reach them.

The run's deadline is the outermost box, the **run's box**. `deadline_s` in the run table,
`[run]`, gives it; `contraagent run --deadline-s` gives it too. Boxes nest: a task is held
to every box it is in, the run's included, and the deadline of a box is never later than
the deadline of the box it is in. So the earliest deadline counts, and a deferral names the
outermost box whose deadline passed: when an inner box took the deadline of the box around
it, the outer box catches the deferral. `contraagent.time_box()`, with no
seconds, gives the box the code is in: the innermost box it entered, or, at the top level,
the run's box. Flow code does not enter the run's box, so a deferral by the run's deadline
always reaches the code that awaits the task.

#### Clean-up past the run's deadline: shield boxes

The run's box has no block in flow code, so no code comes after it. Clean-up that must run
past the run's deadline goes in a shield box, `contraagent.time_box(seconds, shield=True)`:

::code{file="examples/deadline/flow.py" from="    async with contraagent.time_box(10 * 60, shield=True)" to="    return None"}

A task created in a shield box launches past the deadlines of the boxes outside it, the
run's included, until the shield box's own deadline. That deadline is `seconds` from when
the block enters the box, and never later than the end of the run's **grace window**:
`grace_s` in the run table (900) after the later of the run's deadline and the start of the
invocation. The grace window bounds every clean-up of an invocation. Past its end no task
launches: a task of a shield box is deferred with the cause `grace_window`, which no box
catches. An invocation that begins past the deadline, as a resume can when the
deadlines are kept, still launches the tasks of its shield boxes for a whole `grace_s`. A
box inside a shield box holds its tasks as any box does.

#### How the queue orders near a deadline

Inside a box, the queue orders for its deadline as for the run's: from a quarter of
`seconds` before the deadline (for the run's box, `slack_s` in the run table) its tasks go
before the others, the shortest remaining work first. A task is late when its finish chance
is below 0.35: the share of the past tasks with the same kind, flow path and loop passes
whose own time and the work after them fit in the time left
(`JournalEstimates.finish_chance`), asked again as tasks finish. A late task goes last. It
still starts when a slot is free, since an idle slot finishes nothing; it is deferred only
when other tasks take every slot. A task with no history and no `estimate_s` is never late.
A task of a shield box is ordered for the deadline of its own box, not for the deadlines
outside it. The queue sees it only once the flow enters the shield box, so clean-up does not
go first as the run's deadline nears.

#### Deferred tasks and the end of the run

Flow code that awaits a deferred task receives `TaskDeferred`, unless the box that deferred
it caught it first, before the grace window ends and after it, during the run
or on a resume that begins past it. A flow that catches it can do its clean-up, such as
writing the row that says the deadline passed, and return. The deferred tasks are in
`RunReport.deferred`, not `failed`: a flow that caught the deferral and returned leaves the
run ok, and `contraagent run` exits 0. The run ends once no task is queued or running and
every flow call has ended. The deadline of every box comes by the end of the grace window.
A flow call that still waits then for something other than a task is closed; a top flow call
closed so did not return, so it is in `RunReport.flow_errors` and the run is not ok.

A box is also a source of an `Arrivals`: its one item arrives once its deadline passed (see
[Deadlines](#deadlines)). A flow that reads the run's box in one order with the results, the
rows and the questions of its tasks knows the place where the time of the run was up:

::code{file="examples/deadline/flow.py" from="async def reviews_until_the_deadline(" to="async def review_in_time("}

Here a run table of `deadline_s = ...` gives the run its deadline, and the summary, in a
shield box, launches past it within `grace_s`. In a run with no `deadline_s` the run's box has
no deadline (`box.deadline` is None): it gives nothing, and an `Arrivals` passes over it, and
a shield box holds its tasks to its own deadline only.

#### How the deadlines are fixed

The operator chooses once, in `[run] deadline_from` or with `--deadline-from`, how every
deadline of a run is fixed: the run's, and the deadline of every box in its flows. Flow code
does not choose it.

| `deadline_from` | The deadlines are fixed | The run's deadline counts from (`run.json`) |
|---|---|---|
| `"invocation"`, the default | on each invocation: a resume has the whole `deadline_s` again, and each box counts again from when the resume enters it | `started_at` |
| `"run"` | on the run's first invocation: each box keeps the deadline it got as the first invocation entered it, through every resume of the run; a run that resumes from another (`resume_from`, `--resume-from`) fixes its own | `first_started_at` |
| `"chain"` | on the first invocation of the run's chain of runs: a run that resumes from another takes that run's deadlines, so they hold across every run of the chain | `chain_started_at` |

The run records the deadline of each box as the block enters it, before the box exists
(`deadlines.jsonl`), by the id of the flow call that entered it and the box's number among
the boxes of that flow call. Under `"run"` and `"chain"`, a resume gives a box that the same
flow call enters again as the same number the recorded deadline, so a box whose time is past
defers its tasks at once. A box's arrival in an `Arrivals` is something the flow read: a
resume gives it at the place the run recorded, whatever `deadline_from` says.
`deferred.jsonl` names the box that deferred a task (`cause.time_box`), `flow_calls.jsonl`
records each box a flow call entered, again once it caught a deferral (`expired`), and
the monitor shows them.

### Cancelling a task

Flow code cancels a task through what its task call returned: `pending.cancel(reason)`, with a
line of text that says why. Any task can be cancelled so, with or without
`.options(cancel_unawaited=True)`. The run writes the cancel to its cancels log
(`cancels.jsonl`), on disk, before it stops the task, so the cancel is a fact of the run. The
monitor shows a cancelled task with its reason.

::code{file="examples/cancel/flow.py" from="async def review_security_first("}

`cancel` returns True when the cancel holds. It returns False and changes nothing when the
task's result came first, and while the run stops (an interrupt, or the end of the run). A
second cancel of a task records nothing, the first reason stays, and it returns True, as a cancel
of a task the run recorded a cancel of does in every invocation. On a resume, a cancel of a task
the resume skips because it finished returns False: its result came from the earlier invocation;
a cancel of a task the resume skips because an earlier invocation cancelled it returns True. A cancel that cannot be
written, as on a full disk, raises `OSError`: nothing is cancelled, and the task goes on.

A cancel stops the task as follows, whether flow code or the run made it. A queued task leaves
the queue and is not launched. One that waits for an answer ends its attempt without a launch,
as [Waiting for an answer](#waiting-for-an-answer) says. A running agent task has its launch
stopped within a second, and no other hop, correction round or attempt of it launches; a
backend that does not run its process through contraagent's `run_process` cannot be stopped,
and its result is kept when it returns. A running Python task runs to its end and keeps its
result: its function runs on a thread, which cannot be stopped. The cancel wins over the task's
own result: an attempt that ended ok as the cancel came is in the journal as it ended, and its
output never reaches flow code. The journal row of an attempt that ended `cancelled` holds the
cancel's reason. The files a cancelled task created under its `changes` patterns are removed as
those of a failed attempt are.

A cancelled task ends with stop `cancelled`: not ok, not retried, and not a failure
(`RunReport.cancelled`, never `RunReport.failed`). The report counts it on its own, never as
done or ok (`summary["cancelled"]`), and a cancel does not make the run fail: a run whose flow
cancelled the losers of a race is ok. Flow code that awaits a cancelled task gets the cancel
once the task ended: `TaskFailed` with the stop `cancelled`, whose `result.reason` is the
reason. A top flow call that lets it pass ends with a flow error, which does make the run fail.

By default a task runs to its end whatever happens to the flow call that created it, as a task
nothing awaits does: its result is in the run and in the journal, and a resume uses its output.
A flow call is closed when a sibling in its `asyncio.TaskGroup` fails, when it waits for what
can never come, when flow code cancels its asyncio Task, or when the run ends before it returns.
A task called with `.options(cancel_unawaited=True)` is cancelled once the flow call that
created it returned or was closed and no flow call waits for it, for the reason `unawaited`. A
flow call that raised cancels nothing it created: its error may be a bug of the flow code, and
a resume after the fix then uses those tasks' results.

Cancellation is for work whose output is no longer needed when nobody waits for
it: several probes of one change, of which the first blocking finding settles the
review. Only a flow call that waits counts. One that holds the task's call and
waits for it later does not: when the flow call that created the task returns or is
closed before that wait begins, the task is cancelled, and the wait raises `TaskFailed`.
So a task call that a flow call returns to its caller unawaited takes no
`cancel_unawaited=True`.

::code{file="examples/cancel/flow.py" from="async def run_probe("}

A cancel holds in every later invocation of the run, unless the flow call that made it had
received a result that a resume does again, as [What a resume runs again](#what-a-resume-runs-again)
says. A resume does not start again a task whose cancel holds: it gives flow code the rows the
task emitted before its cancel, in their order, through `async for` or an `Arrivals`, as it
gives those of a task it skips, and then the same cancel, with the recorded reason. So an
`Arrivals` follows its record across the cancel. A run that resumes from another copies its
cancels log, and keeps its cancels too. What the end of a run stops is no cancel: a task that
no flow call waits for as the run ends is not cancelled, and a resume runs it.

The same holds when the run ended while a cancelled task still ran, as a Python task does until
its end. Before it starts anything, the resume records that attempt in the journal as the cancel,
and ends the life of the rows the task emitted in it; then it gives those rows and the cancel. When
it cannot write them, as on a full disk, the resume stops with an error before it starts any task
or runs flow code, and the next resume records them.

### Checkpoints

A Python task may run again: a fresh attempt after an exception of its `retry_on`, a
resume after the run failed or was killed, and a run that resumes from the run. A piece
of work it must not do twice, or a value it must not draw twice (an id, a time, a
resource it created), goes into a checkpoint: `contraagent.checkpoint(name, fn)`. The
first call calls `fn` and records the JSON value it returns in the run's records. Every
later call of the same name, by a run of the task with the same fingerprint, returns that
value from the record without calling `fn`:

::code{file="examples/checkpoint/flow.py" from="@python_task" to="async def reports("}

A value belongs to the task's key and fingerprint. A change of the task's params, its
definition or its outside state gives it another fingerprint, and the next run calls
`fn` again and records its own value. When `fn` raises, nothing is recorded, and the next
call calls it again. `fn` returns a JSON value (a dict with string keys, a list, a string,
a number, a bool or None), and gets it back equal: a tuple or a model raises `TypeError`.
The values are the task's own. Flow code never reads them, and they are not emitted
rows, so no cap of the kind applies to them. A run that resumes from another
copies them with the rest of its records.

Each call is a run step. `contraagent.testing.RunSteps` notes it with the task's attempt,
the name, the value, and whether the value came from the record, so a test that replays
a run on a model of its own aligns the model with the task's work
([Testing](testing.md#test-the-steps-of-a-run)). A checkpoint whose `fn` only returns
what holds at that point, `contraagent.checkpoint("parsed", lambda: {"files": 3})`, marks
a phase of the work: a later attempt gets the first attempt's value back.

### Claims: one task at a time on a name

Tasks run together unless something keeps them apart: their kind and their
unit lock nothing. A task that must have something to itself while it runs, a
topic's file, a heavy tool, claims it by name: `claims=[...]` on its
declaration. One task at a time holds a name, whatever its kind and wherever
the flow created it; a task that claims nothing runs beside any other.

A claim is a template, filled in when the task is created: `{unit}`, `{kind}`,
`{key}` (the task's key, `~n` included: the second task a flow call creates of one
kind and unit, with no key in its call options, claims `<kind>-<unit>~2`), and `{params.<name>}`, a parameter of the task call. A parameter that holds a list gives one name per element, so a task
over several topics claims each of them.

::code{file="examples/claims/flow.py" from="style = agent_task(" to="lookup = agent_task("}

::code{file="examples/claims/flow.py" from="def topics("}

No two of `style`, `terms` and `merge` write one topic at once; `merge` names both
topics and claims both, so it waits while a write of either runs. `triage` claims
nothing and runs beside the writes of its topic. Two topics are two names, so their
writes run together.

`claim_capacity` lets more than one task hold a name: a key is a name or an
`fnmatch` pattern, and a pattern gives each name it matches a capacity of its own
(`{"heavy:*": 2}`: two tasks at a time on each `heavy:` name). A name's own entry
outranks a pattern, and the longest matching pattern outranks the others; a
capacity of 0 starts no task that claims the name. A limit that many tasks share
needs one name that they all claim: a pattern does not share its capacity. The
run table holds them as `[run.claim_capacity]`.

A capacity may instead be a table of what one running task that claims the name needs of the
host, a `PerTask`: `memory_mb`, `cores`, or both. Tasks that each start a local
server of about 1.5 GB claim one name, and the host's free memory sets how many
run at once:

::code{file="examples/claims/flow.py" from="lookup = agent_task(" to="def topics("}

A program gives it as `Pipeline(config={"run": {"claim_capacity": CLAIM_CAPACITY}})`, and a
config file as `index = { memory_mb = 1500, cores = 1 }` in `[run.claim_capacity]`. Give as
`memory_mb` the most memory one task takes, its coding agent and every process it
starts included.

Each running task with a `PerTask` claim holds its `memory_mb` from its start until
it ends, or what its processes take when that is more. A server that takes its
memory late is held all the same, and one that took its memory is counted once.
Each time the queue tries to start such a task, it reads the free memory and what
the running tasks' processes take, and checks two conditions. The holds, the new
task's `memory_mb` and the memory that other programs took must fit in the
baseline: the free memory read while no such task runs. The free memory now must
also hold the new task's `memory_mb` and what the running tasks hold but have not
taken yet. Tasks that start on one reading count each other's `memory_mb`, so a
burst of starts does not take more than the memory holds.

The free memory is what the OS reports as available (on Linux `MemAvailable` of
`/proc/meminfo`); where the OS reports none, memory does not limit the name. What a
task's processes take is the memory that the processes in its coding agents'
process groups do not share with other processes. A Python task runs inside the
run's own process, and a process can leave its agent's group, so what they take
counts as other programs' memory while the task's `memory_mb` stays held. The cores allow at most the
usable cores divided by `cores`, and one task where that is none. While no running task
holds memory by a `PerTask` claim, one starts whatever the memory, so a run always goes
on even on a host short of memory. The memory is the host's: the tasks of every
`PerTask` name share it, also the names that one pattern matches. A larger `memory_mb` than a
task takes holds back other tasks. A waiting task starts as soon as a task ends or
the memory frees, while the others still run.

A claim that names `{params.<name>}`, where `<name>` is no field of the task's params
model (for a Python task, no parameter of its function), raises where the task is
declared. A claim that names `{unit}` on a task with no unit, or a parameter the call
does not give, raises at the task call; so does a parameter that holds an empty list,
which would claim nothing. Claims are not part of the fingerprint: they change
when a task runs, not what it does. Tasks that would change the same files can also
each work in a directory of their own, and run at once
([A working directory of its own](#a-working-directory-of-its-own-git-worktrees)); a
claim then keeps apart what is not a file, such as the git commands that change the
one repository. The plan records each task's claims, and the
monitor shows them in the task's detail.

### Services: a server that the tasks of a claim share

Some tasks need a long-lived helper while they run: a worker service, a database, a
local server. A **service** is the helper a claim name stands for. `Pipeline(services=)`
names it by the claim name, and its value (`Service`) is a function of the name that
returns a context manager: entering it starts the service and gives its address, a
string its tasks reach it by (None when there is nothing to reach); exiting it stops
the service.

::code{file="examples/services/flow.py" from="@contextlib.contextmanager" to="def topics("}

::code{file="examples/services/flow.py" from="def pipeline("}

A task that claims the name holds the service while it runs. The first such task
starts it, before its first attempt; a task that claims the name while it starts
waits for that start. Every task that claims the name shares the one service, as many
at once as the name's claim capacity lets ("Claims", above), and the service runs
until the run ends. It runs in the run's own process, not in a launch: a process it
starts is no process of a launch, so the end of a launch does not stop it. A key may be an `fnmatch` pattern, as in `claim_capacity`: a
service under `db:*` is started once for each name it matches (`db:alpha`, `db:beta`),
and is given that name.

A task reaches the service by its address. A Python task calls
`contraagent.service_address(name)`; an agent task's coding agent finds it in the
variable `CONTRAAGENT_SERVICE_<NAME>`, the name in capitals with each character but a
letter or a digit turned into `_` (`db:alpha` gives `CONTRAAGENT_SERVICE_DB_ALPHA`):

::code{file="examples/services/flow.py" from="@python_task(claims=" to="summarize = agent_task("}

::code{file="examples/services/flow.py" from="review = agent_task(" to="class _Lookup("}

The call file does not name the variable, so the role or the instructions do. For a
service under a pattern, whose variable differs from unit to unit, the flow can pass
the variable's name in the task's params.

The run's end stops every service still running, the last started first: a run that
returns, a run that raises, and a run stopped by Ctrl-C or SIGTERM. A process killed
outright (SIGKILL) runs no stop.

A start that raises fails the task that started it, and every task that claims the
name later in the run, with stop `launch_failed` and the start's exception as the
reason (`service 'index' did not start: OSError: ...`); the other tasks of the run
still run. By default the start is not tried again in the run. With the run table's
`service_cooloff_s`, the failure holds only for that many seconds: the
first task that claims the name after them tries the start again, and the tasks
before it still fail at once. A task that failed this way gets its one retry of a
`launch_failed` within `retry_wait_s`, so a cool-off shorter than `retry_wait_s` lets
some retries find the service started again. A service whose start fails only for
a moment can instead retry inside its own start. A resumed run starts it again for
the tasks that run again; a task the resume skips starts nothing. A stop that raises
is recorded with its exception, and the service counts as stopped.

`services.jsonl` records each start (the task that started it, its address, how long
it took, or the exception) and each stop (why: `run_end`, `interrupted` or `restart`),
and the monitor shows each start of a service with its stop (`Plan.services`). The
service's stop reads the same cause through `contraagent.service_stop_cause()`, as
[A helper that outlives each launch](#a-helper-that-outlives-each-launch-restarted-on-request)
shows. `Pipeline.check` warns about a service that no task of the run claims, and fails
a task that claims two services whose names give one variable.

A service is a function, so it is not an argument of the command line: a pipeline
with services is checked and run from a program, `Pipeline(config, services=...)`
with `.check(...)` and `.run(...)` (the example's `pipeline()`; `examples/runner/run.py`
is such a program). `contraagent check` and `contraagent run` know no service, and a
Python task that calls `service_address` in such a run raises `KeyError`, which says
that the pipeline defines no service of that name.

A stub run and a replay start a service only for a task that really runs: a Python
task whose function runs (a kind that `execute` matches), and an agent task that launches a coding agent (a task with no
recording, under `record_missing`). A task they play holds no service: no service
starts for it, and its launch has no `CONTRAAGENT_SERVICE_<NAME>` variable, so a
stub's reply finds none. A scope ("Around each attempt", below) suits a helper of one
attempt; a service suits one that the tasks of a claim share.

#### A helper that outlives each launch, restarted on request

A launch ends with its processes: as [the processes of a launch](security.md#processes-and-files)
say, a server that a coding agent starts with a command is stopped as its launch ends,
also one in a session of its own. A helper that later attempts and other tasks use must
therefore not be started by the agent. It is a service: the run starts it in its own process, keeps it across the
launches of the tasks that claim its name, and stops it as the run ends.

A task that finds the helper broken asks flow code to restart it. An agent task asks a
[question](#rows-and-questions-a-task-sends), and flow code answers it with the output of
a Python task that calls `contraagent.restart_service(name)`. In the example, `build`
claims the cache server, and `restart_cache` restarts it:

::code{file="examples/restart/flow.py" from="class RestartCache(BaseModel):" to="class Build(BaseModel):"}

::code{file="examples/restart/flow.py" from="build = agent_task(" to="async def build_all("}

::code{file="examples/restart/flow.py" from="#: The directory the cache server serves" to="def pipeline("}

`restart_service(name)` stops the service of `name` when it is up and starts it again at
once, in the run's process, for the Python task that calls it. It returns when the start
has ended, with the address the start gave. The task that restarts the service claims no
name of the task that asks, as [Waiting for an answer](#waiting-for-an-answer) says: the
task that asks keeps its claim while it waits, so a task that claims the same name would
wait for it to end. A restart starts the service whatever its last start did, so it also
starts again a service whose start raised, before its cool-off has passed.

The restarted service may give another address. A task that holds the service while it
restarts keeps the address it was given. A task that starts to hold it later is given the
new one, and so is the answer round of the task that asked, in its
`CONTRAAGENT_SERVICE_<NAME>` variable. `services.jsonl` records the restart as a stop with
the cause `restart`, then a start for the Python task that restarted it, and the monitor
shows each start with its stop. The run's end stops the restarted service as it stops
every other.

A service's stop can read why it stops. `contraagent.service_stop_cause()`, called in the
stop, which is the code after the `yield` of a `contextlib.contextmanager` service or the
`__exit__` of a class, returns `restart` for a restart, `run_end` for the run's end, and
`interrupted` for a run that a signal stops: the cause that `services.jsonl` records with
that stop. A service can so keep its state for the start that follows a restart, and clean up
at the run's end. The example's cache server keeps its log through a restart, so the
restarted server writes after the lines of the one that failed, and removes the log at the
run's end. `service_stop_cause()` returns None anywhere else, also in the exit that undoes a
start whose address is not a string. Whatever the cause, the stop is the same call of
`__exit__` with no exception, so a service that does not read the cause stops as before.

When the start raises, `restart_service` raises `ServiceFailed`, and the Python task
fails. The service is then down, and rests as after any start that raises: a task that
claims its name fails until the cool-off has passed, and a later restart tries the start
again. While the run is ending, `restart_service` raises `ServiceFailed` and stops
nothing. It raises `KeyError` for a name that stands for no service, and outside a Python
task of the run, as in flow code. A resume skips a restart task that finished, as it skips
any task, so the questions of a task the resume skips restart nothing.

### Large inputs: input files

A task call copies its params into the call file. A long text that one task wrote and
another reads would be copied too: the call file grows, and a coding agent cannot read
a very long file in one step. A large input goes to a task as an input file instead,
`InputFile(path)`, which is a field of a params model or a parameter of a Python task.
The task is given the file's path and the SHA-256 of its content, taken at the task
call, and reads the file itself.

::code{file="examples/input_file/flow.py" from="class ReviewParams" to="draft = agent_task("}

::code{file="examples/input_file/flow.py" from="@python_task" to="async def reports("}

- The params hold `{"path": ..., "sha256": ...}`, the path relative to the task's
  working directory: the `cwd` of its call options, else the run's (`Pipeline(cwd=)`).
  A relative path given to `InputFile` is relative to it too. A file of an
  [input root](#files-outside-the-working-directory-input-roots) is held as
  `{"root": ..., "path": ..., "sha256": ...}`, the path relative to the root. The JSON
  Schema of the params model in the call file (`params_json_schema`) tells the agent to
  read the file with its tools. A light launch (`tools=()`) has no tool to read a file,
  so give it the text as a `str` field.
- A task's output goes by its output file: `pending.input_file()`, once the flow has
  awaited the task. It is a file of the input root `out`, the run's `out/` directory,
  and raises `ValueError` for a task that has no output, has not finished or did not
  succeed. A file that is there before the run goes by its path,
  `InputFile("in/spec.md")`.
- The file is in the task's working directory, or in an input root. A relative path
  that climbs out with `..` raises `ValueError` where the `InputFile` is made. An
  absolute path outside them, a symbolic link to a file outside them, and a path that
  names no file raise `ValueError` at the task call.
- The fingerprint holds the root, the path and the hash. A resume runs the task again
  when the file has other content, and also when the same content is at another path;
  while all three are the same, it skips the task, wherever the root's directory is. The journal keeps the digest of the input
  files as a part of their own (`input_files` of `fingerprint_parts`), so a file with
  other content is not a [divergence](#what-a-resume-runs-again).
- When the task is about to start, the file must still have the content it had at the
  call. A file that changed or is gone refuses the task (`invalid_input`), and the
  reason names the file. So a task that writes the file finishes before the task call
  that gives it: the flow awaits it first.
- A Python task is given an `InputFile` whose `path` is absolute, whose `root` is the
  one it was given with, and whose `sha256` is the hash taken at the call.
  `read_text()` and `read_bytes()` check the content against it: a file that changed
  while the task ran refuses the task (`invalid_input`). It can give the same
  `InputFile` to another task call.
- When the path is the output file of a task whose result had reached the flow call
  that gives the file, that task is in the given from of the task the file is given
  to, by the same rule as an output given as a value.

#### Files outside the working directory: input roots

A file outside the task's working directory, such as a data set in `/srv/corpus`, goes
to a task as a file of an input root. The run names each root and its directory:
`Pipeline(input_roots={"data": "/srv/corpus"})`, or `contraagent run --input-root
data=/srv/corpus`, one option for each root. The flow gives a file of it as
`InputFile("2026/x.csv", root="data")`.

- A root's name is lowercase letters, digits, `_` and `-`, and starts with a letter.
  `out` is the run's own: the root of its `out/` directory, where the output files are.
  A relative directory is relative to the run's working directory, and each one must
  be a directory when the run starts (`ValueError`, before anything is written).
  `run.json` records the roots (`input_roots`).
- The params, `plan.jsonl` and the fingerprint hold the root's name and the path under
  it, never the directory. A run resumed with the root at another directory skips the
  tasks whose files have the same content, and a replay can point a root at another
  directory with `--input-root` ([testing](testing.md)).
- The call file holds the file by its absolute path, `{"path": "/srv/corpus/2026/x.csv",
  "sha256": ...}`, so the agent, its validators and the stop hook read it as any other
  file. Every coding agent may read the roots ([security](security.md)).
- An absolute path under a root the run names raises `ValueError` at the task call,
  and the error names the `InputFile(..., root=...)` to write instead. An output file of
  the run given by its path is a file of `out` all the same. A root the run does not
  have raises `ValueError` at the task call, and `contraagent check` reports it.
- A task with its own working directory (`.options(cwd=)`) takes files of that
  directory and of the input roots. To give a task in a git worktree a file of the main
  tree, name the main tree as a root: `input_roots={"repo": "."}`.

The declaration decides whether a param is a value or a file, never the size of a
value or where it came from: a field typed `str` always holds the text, and a field
typed `InputFile` always holds a path and a hash. A path given as a plain `str` puts
only the path in the fingerprint, so a file with other content at the same path would
not run the task again.

### Files a task changes

An agent task whose work is files in the working tree, beside its output,
declares where with `changes`: `Path.glob` patterns relative to the task's working
directory (the `cwd` of its call options, else the run's), filled in like `output_name` (`{unit}`, `{key}`, `{kind}`). A pattern
that matches a directory covers everything under it. Each attempt's journal row
then holds its changes (`created`, `modified`, `deleted`), and the files a
failed attempt created (a timeout, a run of failed checks) are removed, with the
directories it created for them (`removed`). A modified file is not restored.

The files of a failed attempt can show why it failed: the notes of a long analysis
that ran out of time, a draft that did not pass its checks. A kind declared with
`keep_failed_changes=True` leaves them in place, and
its journal row lists them as `kept` in place of `removed`. The next attempt starts
from the tree with them in it, as a resume does: it sees them as files that exist,
so what it writes over them is `modified`, and a file it does not touch stays.
Nothing tells the agent about them; a role that must start from a clean directory
removes them itself, or the kind does not keep them. A kind that keeps them needs
`changes` patterns: without any, the declaration raises. Only the declaration keeps them,
as they change the tree the next attempt starts from; a task table refuses the key.

::code{file="examples/changes/flow.py" from="study = agent_task(" to="def pipeline("}

A file is attributed to the task whose attempt ran when it changed, and a failed
attempt removes the files it created. Two tasks whose patterns may cover the same
files therefore never run at once: they **conflict**, and the queue starts neither
while the other runs, or while its attempt waits for an answer (see [Waiting for an
answer](#waiting-for-an-answer)). Their patterns are compared, not the files, so `src/a*.py` and
`src/*b.py` conflict, as `src/ab.py` fits both. They are read as a file system that
tells names apart by neither case nor Unicode form reads them, with a `?` or a set
read as `*`, so `Docs/**` and `docs/a.md` conflict too. Each pattern is relative to
its task's working directory, and two tasks in directories of which one is under the
other conflict when a file under both may be covered by both. Give each task a
directory of its own (`{unit}` in the pattern) to let the tasks run together.
`contraagent check` warns of the tasks that run one at a time for this, among those
its flow creates before its first wait.

A pattern that starts with `!` leaves out what it matches, and everything under a
directory it matches, whatever the other patterns cover: `["**", "!.git/**",
"!**/__pycache__"]` is every file of the working directory but the version control
directory and the caches. The scan does not enter a directory left out this way, so a
large one costs nothing. A list of `!` patterns alone covers nothing and raises where
the task is declared. `.gitignore` is not read: the files a task writes are often
ones it lists.

A file is counted as the change of the attempt that was running when it changed.
Two tasks that conflict never run at once, so a file's change is one task's. A file
that two patterns reach by two names (a symbolic link inside the working directory)
is not seen as one: keep the patterns to one name of each directory.

### A working directory of its own: git worktrees

An agent task works in the run's working directory (`Pipeline(cwd=)`) unless its call
options name another: `implement.options(cwd=tree)(unit, change)`. Its coding agent
runs in that directory. The call file's `cwd`, the `cwd` a validator takes, the
directory a `CommandValidator` runs in, its `changes` patterns and the relative paths
of its input files are of it too. An input file is then a file of that directory or
of an [input root](#files-outside-the-working-directory-input-roots), an output file of
the run among them. A relative `cwd` is relative to the run's working
directory, and the plan records the absolute path (`cwd` of `plan.jsonl`). The
directory need not be there at the task call: a task that makes it may run first.
When the task starts, a path that is not a directory refuses it (`invalid_input`).

Where a task works is not part of its fingerprint, as the run's working directory is
not: two worktrees with the same content give one task the same fingerprint, and a
resume skips a task whose directory is gone. A task whose result depends on the state
of the tree declares it with `outside_state=`, or takes the commit it starts from as a
param. A Python task has no `cwd`: it takes its directory as a parameter.

Each unit's change can be made in a git worktree of its own, so that the units run at
once without touching one file, and is then merged into the branch the run's working
directory has checked out. contraagent does not make the worktrees or merge them: the
flow does, with Python tasks.

::code{file="examples/worktrees/flow.py" from="def tree_of(" to="class Change("}

::code{file="examples/worktrees/flow.py" from="def resolved(" to="async def changes("}

- `contraagent run` starts in the repository, with a clean working tree; the runs
  directory is ignored by git or outside the repository. A worktree holds only the
  files git tracks: the `worktree` task also makes what the agents need that git does
  not track, such as `.env`, `.venv` or `node_modules`.
- The worktrees are outside the run's working directory. One inside it would be seen
  by the `changes` patterns of the tasks that work there, and by a recording, which
  compares only the run's working directory ([Testing](testing.md)).
- The checked-out branch moves only forward (`--ff-only`). A merge that conflicts
  stays in the unit's worktree, and `resolve` resolves it there: its validator reads
  that worktree, since its `cwd` is the task's. A project with tests runs them there
  too, in the same validator. The loop ends at `max_passes` (`TooManyPasses`).
- The git tasks claim `git`, so one runs at a time. They are declared
  `on_resume="run_again"`, and each one does nothing when its work is already done, so
  a resume runs them again safely.
- A unit that fails leaves its worktree for a person to look at, and
  `return_exceptions=True` lets the other units go on.
- A stub run and a replay play Python tasks unless they execute them: run the git
  tasks for real with `StubAgent(execute=["worktree", "land", "remove_worktree"])`, or
  `--execute`.
- Codex writes only in its working directory and its own temporary directory, so
  contraagent lets it write in the run's `out/` too when that is outside the task's
  working directory; so it does for Claude Code and agy (`--add-dir`) and opencode
  (`external_directory`). An omp launch reads `.env` and `.omp/` of the task's working
  directory, which a worktree holds only when git tracks them.

### A task that finds something missing

A task can find that it lacks something the run could provide: a document, a
setting, the output of another kind. Its output model says so in a field of its
own, and the task still writes what it can. The field's description tells the
agent what to put there, as for any other field:

::code{file="examples/missing/flow.py" from="class Review(" to="class Fetched("}

The flow reads the field at the `await` and acts on it. Here it runs the task that
provides each missing document and runs the review again with the documents it now
has; the second review of a unit has the key `review-<unit>~2`. The `while` loop ends
when nothing is missing or nothing new was found, and `max_passes` bounds it as any
other loop:

::code{file="examples/missing/flow.py" from="def review_unit(" to="def reviews("}

What stays missing is not a failure: the task ended ok, and its output says what it
lacks. The flow logs each open item as a row of a [pipeline log](#a-pipelines-own-records),
and a run panel shows the rows in the monitor ([panels](monitor.md#your-own-views-panels)):

::code{file="examples/missing/flow.py" from="def missing(" to="#: What"}

When only a person can provide the item, the run ends with the item open. To have a
resume (`--resume`) run the task again once the item is there, declare the place the
task reads it from with `outside_state=` ([What a resume runs again](#what-a-resume-runs-again)): its fingerprint then changes when
the item appears.

### A loop that stops when it stops improving

A loop that revises a draft until a critique finds nothing may never get there. Each
pass costs tasks, and after a few passes the draft often stays as good as it is. Such
a loop needs three ends: a measure that has not changed for a few passes, a largest
number of passes, and a deadline. Each one is plain flow code over what contraagent
already has, and the loop returns the last draft whichever end it reaches.

::code{file="examples/converge/flow.py" from="async def refine("}

The measure is a value the flow computes from the outputs it receives, here the
critique's `open_issues`, compared with `==` to the values of the passes before.
`refine` stops when it has not changed for `flat` passes in a row. A resume gives the flow
the recorded outputs of the skipped tasks in the same order, so the loop computes the
same values and stops at the same pass.

The largest number of passes is the range of a `for` loop. When `range(passes)`
ends, the loop ends as any `for` loop does, and the flow goes on with the last draft.
A `while` loop under `max_passes` does not end that way: `max_passes` guards against a
loop that never ends by mistake, and the pass after it raises `TooManyPasses`, a flow
error that leaves the run not ok. A loop whose bound is part of its design takes a
range, and `max_passes` stays the guard.

The deadline is a time box: `refine` runs its loop in `async with
contraagent.time_box(seconds) as box`, since flow code has no clock to read. Past the
deadline, the next critique or revision is deferred; the box catches the deferral and
ends the block, and `refine` reads `box.expired` after it and returns the draft it has. With `deadline_from = "invocation"`, the
default, the box counts again from when each invocation enters it, so a resume gives the
loop the whole `seconds` again: the passes an earlier run finished are skipped at once,
and the time goes to the passes that are left. A loop that stopped on its time box may
therefore go further on a resume. With `"run"` or `"chain"`, the box keeps the deadline
it got first, and a resume past it defers the next pass at once.

The measures and why the loop stopped are kept with `contraagent.save` in the
pipeline document `refine-<unit>` ([A pipeline's own records](#a-pipelines-own-records)), not with
`contraagent.log`. A resume runs the flow again from its start, so a row logged after
the loop would be appended once more on each resume, while `save` writes the same
value in place of the old one. After a run in which alpha's critiques find 5 open
issues, then 2 three times, `pipeline/refine-alpha.json` holds the following, and a
resume leaves it the same:

```json
{"open_issues": [5, 2, 2, 2], "why": "flat"}
```

`why` is `flat`, `ceiling` when the range ended, or `time box`.

### Around each attempt: scopes, enrichers, journal columns

`Pipeline(scopes=, enrichers=, row_extras=)` hooks each attempt of a task, agent or
Python. A scope (`TaskScope`) is a function of the task that returns a context manager,
entered around each attempt: around every hop of an agent task, around the input check,
the call and the output check of a Python task.
A scope that raises fails the task. A Python task's exception is the attempt's result,
so the scope exits without one. An enricher (`ResultEnricher`) sees the task before
and the result after (an agent task's after its changes are recorded), and may return
the result with a `payload` added or `ok` and `stop` changed
(`dataclasses.replace(result, ...)`: a task and a result are frozen);
`row_extras(result)` adds columns to the journal row. The monitor shows each such
column under its own name, in the history and in the task's attempts (the API names
them: `RunSummary.row_extras`). Here an enricher names what each attempt did to its
topic (the files of `changes`, above):

::code{file="examples/changes/flow.py" from="write = agent_task(" to="def topics("}

`row_extras(result)` returns a dict of columns, `{}` for none; it is called once per
attempt. A result carries no output, so a column made from a task's output reads the
task's file, under the run's `out/` at the path its kind's `output_name` gives. Here a
`severity` column comes from each review (`examples/runner/run.py`):

::code{file="examples/runner/run.py" from="def severity_column(" to="def rest_past_80("}

Scopes and enrichers see every task. One for some tasks only tests `task.kind`, or
`task.executor` (`"agent"` or `"python"`), and leaves the others as they are. Here a
scope starts a local index server for each attempt of one Python task kind, and stops
it after; a fresh attempt gets a fresh server:

::code{file="examples/scopes/flow.py" from="@contextlib.contextmanager" to="def topics("}

### The engine underneath

The parts under `Pipeline` work on their own (`contraagent.engine`); their docstrings
describe them.

| Part | What it does |
|---|---|
| `Run` | `runs/<id>/`: run lock, `plan.jsonl`, `journal.jsonl`, `flow_calls.jsonl`, `deferred.jsonl`, in-flight markers, the pipeline's own `pipeline/` (the current run of `contraagent.log` and `save` while it is open), resume by key and fingerprint |
| `AgentRunner` / `RetryingRunner` | one agent task: input check, route, credential (skipping one that rests on its quota), launch, validate, failover; progress-aware retry |
| `PythonTaskRunner` | Python tasks in-process, checked by the same contracts |
| `TaskAdapter` | what a domain says about its tasks (prompt, plugin, contracts, changes, env, the confinement filled in for a task) |
| `WorkQueue` | claims and their capacities, caps, the tasks its runner says conflict (`conflicts`), retry, throttle; a greedy schedule by bottom level, then priority, overdue tasks first with the starvation guard (`overdue_s`), and past `deadline_s - slack_s` the shortest remaining work first and late tasks last, deferred only when other tasks take every slot; every queued task finishes once through `follow_up` (run, skipped, refused or deferred) |
| `FlowDriver` | async flows over a `WorkQueue`, for flows that depend on results: each `await` waits for a task or a child flow call, and a failure raises `TaskFailed` there |
| `RoutingPlan`, `Router`, `CredentialRests` | per-kind routing and budgets, the failover chain, and the credentials that rest on their quota or after a refused launch |
| `run_until_valid`, `OutputContract`, `InputContract` | files checked by schema and validators; resume until they pass |
| `CursorStore` | resume cursor: stage, per-unit step, in-flight work, markers |
