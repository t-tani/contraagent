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
| `sleep` | `asyncio.sleep`, `time.sleep`, `asyncio.wait_for`, `asyncio.timeout`, `loop.call_later` | waits through a time box |
| `thread` | `threading.Thread`, `asyncio.to_thread`, `loop.run_in_executor` | runs the work in a Python task |

A read that decides nothing of the path, such as a time that goes only into a log line, is
allowed by a comment on its line: `# contraagent: allow clock: the time goes only into a log
line`. A write is not reported: it gives the flow nothing to decide by. A resume runs flow code
again, so a write there happens again, and a write that must happen once belongs in a Python
task.

The check looks at the code that runs when the flow runs. It follows each function the flow
code names, and each method that the code calls on a value of a class it knows: a parameter
annotated with the class, `self`, a field a model annotates, or a value made by calling the
class. A method called on a value whose class it cannot tell is followed by its name, and a read
found only that way is a warning that names the call. Give such a value a type, a parameter
annotated with its class, and the warning becomes exact. A method that no code calls is not
looked at, even in a class the flow defines or stores, and neither is code that runs as part of
a task: a Python task's function, and a task's `outside_state`. `contraagent docs
Pipeline.check` gives every call the check knows, how far it follows code, and what it cannot
see.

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

Each section of this part explains one case that a flow meets only sometimes, and rests on the
first part only. Read the one the flow needs:

- [Rows, questions, notices and answers](#rows-questions-notices-and-answers): a running task
  and flow code exchange messages.
- [Choosing by arrival order](#choosing-by-arrival-order): a flow decides by which item came
  first, as in a race or a quorum.
- [Time boxes](#a-deadline-over-part-of-a-flow-time-boxes): a deadline over part of a flow,
  and the clean-up after the run's deadline.
- [Cancelling a task](#cancelling-a-task): a task whose output the flow no longer needs.
- [Checkpoints](#checkpoints): a Python task that must not do a piece of its work twice.
- [Claims](#claims-one-task-at-a-time-on-a-name) and
  [services](#services-a-server-that-the-tasks-of-a-claim-share): one task at a time on a
  name, and a server that the tasks of a claim share.

The sections after them explain large inputs, files a task changes, a working directory of a
task's own, a task that finds something missing, a loop that stops when it stops improving,
hooks around each attempt, and the engine underneath `Pipeline`. Each section teaches the case
and names the references that hold its exact rules: `contraagent docs <name>` prints the
signature and the docstring of a public name, and [Concepts](concepts.md) defines each word.

### Rows, questions, notices and answers

A running task and flow code exchange four things while the task runs. They differ by their
direction, and by whether a question waits for a reply:

| Direction | No reply | A question and its reply |
|---|---|---|
| From the task to flow code | a row: `emits=`, the `emit` tool, `contraagent.emit` | a question: `asks=` and `answers=`, the `ask` tool |
| To the task, from flow code or a person | a notice: `pending.notify`, `contraagent notice send` | an answer: `ask.answer` |

All four belong to a life of the task: the task in one invocation of the run. One life holds
every hop and every attempt of the task in the invocation, so a later attempt goes on from what
the earlier ones sent and were sent. A resume begins with every life ended.

#### Rows and questions a task sends

A kind emits rows when its declaration gives `emits=Model` (`agent_task(emits=)`,
`@python_task(emits=)`). A row is final once emitted. It is not the output, which comes through
`await` of the task as for any task. In the example, a survey emits each finding as it has it:

::code{file="examples/emitted/flow.py" from="class Finding(BaseModel):" to="class Coverage(BaseModel):"}

::code{file="examples/emitted/flow.py" from="survey = agent_task(" to="verify = agent_task("}

An agent task emits each row through the `emit` tool of contraagent's own MCP server, which
refuses a row that does not pass the model and says what is wrong. A Python task calls
`contraagent.emit(row)`.

A kind asks a question when flow code must do something before the task can go on: a review
that may not run commands needs the tests run, or an agent needs an analysis that only another
kind may make. Its declaration gives two models, `agent_task(asks=Question, answers=Answer)`,
and the coding agent asks through the `ask` tool of the same server. Work that can go on
without an answer needs no question: the task emits a row and goes on, and flow code sends it a
notice once it knows more. In the example, a review that runs no command asks flow code to run
the tests it names:

::code{file="examples/ask/flow.py" from="class RunTests(BaseModel):" to="class Review(BaseModel):"}

::code{file="examples/ask/flow.py" from="review = agent_task(" to="#: The command that runs tests"}

The prompt of each launch tells the agent how and when to emit a row and to ask, and the call
file holds the JSON Schemas, so the instructions or the role say only what a row or a question
is. Define each model at the top level of an importable module, as an output model. A role that
names its tools (`tools:`) names `mcp__contraagent__emit` or `mcp__contraagent__ask` among
them, and a light launch can neither emit nor ask. `contraagent docs agent_task` gives the rules
of `emits`, `asks` and `answers`, and `contraagent docs emit` those of a Python task's rows.
[Coding agents](agents.md#what-each-one-does) says how each coding agent allows the tools, and
[Testing](testing.md#test-the-stub-agent) how the stub agent emits rows and asks questions.

#### Reading rows and questions in flow code

In an async flow, `async for item in pending` gives each row the task emits and each question it
asks (an `Ask`), once, in the order the task sent them. It ends once the task's result is given,
and `await pending` then gives the output or raises `TaskFailed`. The rows of a task that failed
stay emitted, and the flow may use them. Here the flow verifies the first findings while the
survey goes on, and cancels the survey once it has enough:

::code{file="examples/emitted/flow.py" from="async def audit(" to="async def check("}

A flow that reads rows keeps to these rules:

- Read a task in the flow call that called it. Each `async for` reads every item from the
  first and belongs to the flow call that began it, so a child flow call that needs the rows
  begins its own.
- Give a task created from a row the row's own name as its unit (`verify(finding.id, ...)`),
  so that its key does not depend on the order in which rows came.
- Stop a task whose rows the flow no longer needs on purpose. An open `async for` is a wait for
  the task, and a `break` leaves it open: the task runs to its end. Cancel the task with
  `pending.cancel(reason)`, or read it through `async with contraagent.arrivals(pending)`, whose
  end cancels a task called with `.options(cancel_unawaited=True)`.
- Decide from the items of one task in their order, and from the results the flow awaits. A
  resume gives the items of a task it skips one after another, just before its result, so
  their order against the items and results of other tasks changes. A flow that decides by
  which came first reads through `contraagent.arrivals`, which records
  [the arrival order](#choosing-by-arrival-order).

`contraagent docs Pending.__aiter__` gives the exact rules of a reading.

#### Answering a question

`ask.answer(value)` sends the answer, an instance of the kind's `answers` model, and returns at
once. Here flow code runs the tests that each question names in a Python task, whose output is
the answer:

::code{file="examples/ask/flow.py" from="#: The command that runs tests" to="async def review_all("}

When the review's agent ends its turn on a question with no answer yet, the task stops `asked`
and waits: it gives up its slot while `run_tests` runs, but keeps its claims and the files of its
`changes`. Once the answer comes, the run resumes the same session in an answer round, which
counts with the other rounds of the attempt. The rows `asked` and `answer round` of
[Concepts](concepts.md) say what holds while a task waits and in the round, and
`contraagent docs Ask.answer` gives the errors.

A question waits for an answer only while a flow call reads its task, through an open
`async for` or an open `Arrivals` with the task as a source. Otherwise the run answers it at once
with no value, and the task goes on without what it asked for. The run also answers with no
value each question that nothing else would answer, once no flow code is ready to run and no
task runs, so that no wait lasts forever. These rules follow:

- Begin the `async for` in the flow call that calls the task, before that flow call awaits
  anything, as `review_change` does. The run lets flow code go on until every flow call waits
  before it starts the tasks that the code created, so the reading is open before the first
  question.
- Await the task only once its reading ended. A flow call that awaits the task first waits for
  the answer it would send itself, and gets only the task's result after an answer with no value.
- Give the work of an answer no name the task claims and no file of its `changes`: the task
  holds them while it waits, so such work could start only after the task ended.
- Tell the agent, in its role, to ask every question it has before it ends its turn. Each answer
  round reads the whole conversation again, and costs its input tokens.

#### Notices

A notice is text sent to a task while it is queued or runs. Each session of its coding agent is
handed it at its next turn, and a Python task reads it as it comes. A person who watches the
run, or a program, sends one with `contraagent notice send RUN_DIR KEY TEXT` on the host the run
runs on, with the task's key as the run's plan names it. The command prints the notice's number,
and refuses a task the plan does not name and one that has ended. Flow code sends one with
`pending.notify(text)`.

Write a notice as a plain statement of what changed or what is wanted. Each coding agent is
handed it in [a way of its own](agents.md#what-each-one-does), never in a tool's output, and the
prompt of each session says which line begins a notice. A notice that keeps an agent working is
no correction. `contraagent docs Pending.notify` gives which session is handed which notices, and
when.

#### Notices from flow code

`pending.notify(text)` returns at once a `SentNotice`, and `await sent` gives what became of the
notice: `handed` once a session took it, `untaken` once the task's life ended first, or the
refusal it got as it was sent. A refusal raises nothing. Here each finding of the survey is
verified in a flow call of its own, and the survey, which still runs, is told of each one that is
not real:

::code{file="examples/emitted/flow.py" from="async def check("}

Every notice of flow code has an id, which makes it take effect once in a life of the task. By
default the id is the notice's position among the notices its flow call sent the task, so flow
code that runs again on a resume sends each notice with the same id again.
`pending.notify(text, id="...")` names the notice instead, as `check` names each one by its
finding, so that the survey is told of a finding once, whichever flow call sends it.
`contraagent docs Pending.notify` and `contraagent docs SentNotice` give the outcomes and what a
resume does with each notice.

#### A Python task that reads its notices

A Python task reads the notices sent to it with `contraagent.notices()`, whose iteration ends
once the task's life ends. A Python task that turns each notice into a row is how input from
outside the run reaches a flow while the run goes on. A person sends
`contraagent notice send RUN_DIR python:<kind> TEXT` (the key of a Python task with no unit), and
the flow reads the rows with `async for` and cancels the task once it has what it needs. Here a
person approves or rejects the release note of each unit:

::code{file="examples/inbox/flow.py" from="@python_task(emits=Decision)" to="async def release("}

::code{file="examples/inbox/flow.py" from="async def release("}

The run waits for such a task while it reads its notices, so a flow that does not cancel it
keeps the run going until the run is stopped. A [stub run](testing.md) plays the task, so it
reads no notices and ends at once, unless `--execute` names its kind. `contraagent docs notices`
gives the rest.

#### The caps

Three keys of a kind's task table cap one life of a task: `max_emitted`, the rows and questions
it sends (no cap unless given); `max_notices`, the notices it holds (100); and
`max_notice_length`, the characters of one notice of flow code (4000). A person's notice and an
answer are under no notice cap. With no `max_emitted`, the work that flow code does for the rows
has no bound but the [run spend cap](routing.md#budgets), which bounds the tasks that flow code
creates for them with the rest of the run. `contraagent docs contraagent.config.TaskTable` gives
what each cap refuses.

#### Lives across attempts and resumes

The rows of a life stay emitted across the hops and attempts of the task. A fresh session of an
agent task is told the rows, the questions and the answers of its life after its prompt. A
Python task reads its rows back with `contraagent.emitted()`, so an attempt that `retry_on` gave
it emits only the rows after them. Here a Python task fetches a project's issues a page at a
time and emits each page. A fresh attempt after a dropped connection fetches only the pages
after those it reads back, and the flow summarizes each page as it comes:

::code{file="examples/pages/flow.py" from="@python_task(emits=Page" to="summarize = agent_task("}

::code{file="examples/pages/flow.py" from="async def triage("}

A resume skips a finished task whatever it was sent, and gives flow code its recorded rows and
questions in their order, before its result, so a task created from each of them with the same
params is skipped in turn. Answers to the questions of a skipped task are refused, and its
notices are matched against its recorded life by their ids. A task that a resume runs again
begins a new life: it is handed a person's notices again, not flow code's, and asks its
questions anew. With `on_resume="keep"`, the default, its new life begins with copies of the
rows of its last life, so the fetcher above fetches only the pages after them. A kind declared
`on_resume="start_over"` copies none, for rows that correct or rank the earlier ones. The row
`on_resume` of [Concepts](concepts.md) gives when a task starts over all the same.

The run keeps each task's rows and questions in `emitted/<key>.jsonl`, and its notices and
answers in `notices/<key>.jsonl`; `emitted.schema.json` and `notices.schema.json` describe the
lines ([Compatibility](compatibility.md#run-formats-and-schemas)). The monitor shows them on the
task's page while the run is live, a relay ships them to a hub, and a replay sends the recorded
rows and questions again, in their order.

### Choosing by arrival order

`contraagent.arrivals(*sources)` reads the rows, the questions and the results of several tasks,
the outcomes of notices and the deadlines of time boxes in the order they reach the flow call.
`async for source, item in arrived` gives each item of each source once:

| Source | Its items |
|---|---|
| a `Pending` | its task's rows and questions, in the order the task sent them, then its result: `item` is the `Pending` itself, done, so `await item` gives its output at once, or raises |
| a `SentNotice` | the notice's outcome: `item` is the `SentNotice` itself |
| a `TimeBox` | its deadline, once it passed: `item` is the `TimeBox` itself |

`arrived.add(source)` adds a source while the `Arrivals` is open, so the work that an item calls
for comes in the same order. Two uses need the order. A race starts the same work in several
ways at once, takes the first that ends ok, and cancels the others. Here two attempts at one fix
each work in a git worktree of their own, since two tasks whose `changes` may cover one file
[never run at once](#files-a-task-changes):

::code{file="examples/race/flow.py" from="attempt = agent_task(" to="review = agent_task("}

::code{file="examples/race/flow.py" from="async def fastest("}

A quorum stops once enough verified items came from several tasks. Here surveys emit findings,
a verify task of each finding joins the same `Arrivals`, and the flow stops once `enough`
verdicts say real. A survey's own result comes after its rows, and the flow passes over it:

::code{file="examples/quorum/flow.py" from="async def quorum("}

`async with` closes the `Arrivals` where the block ends. Closing it before its end cancels the
task of each `Pending` whose result it did not give, when that task was called with
`.options(cancel_unawaited=True)` and no flow call waits for it any more.
`contraagent docs Arrivals` gives the errors and the rest.

#### Deadlines

A time box is a source too: its one item arrives once its deadline passed. A flow that waits for
a task for a limited time reads the task and a box through one `Arrivals`, and cancels the task
when the box arrives first:

::code{file="examples/deadline/flow.py" from="async def review_in_time("}

The review is created before the block, so the box does not hold it: the box is only the time to
wait. The flow decides by a time only through a box, never by reading a clock. The run's box,
`contraagent.time_box()` at the top level, arrives once the run's deadline passed.

#### The record of an arrival order

The run records the order in which each `Arrivals` gave its items. A resume follows the record
while the recorded items come from tasks it skips: it gives the recorded item at each place,
whatever order the tasks end in, so flow code takes the path it took. From the first item that
cannot come so, such as a new row of a task that runs again, the `Arrivals` chooses anew in the
order the items arrive. In the race, the resume takes the attempt that won again, and the
attempt that lost stays cancelled. `contraagent docs Arrivals` gives when a resume follows the
record and when it chooses anew.

The record only lets a resume take the path the run took; a resume that chooses anew takes
another path, one that the run could have taken too. So flow code that reads through an
`Arrivals` must be correct for any arrival order, and keeps to two rules:

- Given the same items, it adds the same sources in the same order, at the same items. It
  decides from the items, never from a clock, a file or the state of another flow call, as all
  [flow code keeps to](#what-flow-code-keeps-to).
- What it decides from the order goes into the params of the tasks it creates, as `fastest`
  gives the winning patch to `review`, so that a task whose params changed runs again on a
  resume.

The monitor shows the arrival orders of each flow call, and the first item a resume chose anew.

### A deadline over part of a flow: time boxes

A **time box** puts a deadline over a block of flow code. Enter it with `async with`:

::code{file="examples/converge/flow.py" from="    async with contraagent.time_box(seconds) as box:" to="    contraagent.save("}

The deadline is fixed as the block enters the box: `seconds` from then. Every task created in
the block, and in the flow calls that the block starts, is held to the box: it does not launch
past the deadline. A task that runs at the deadline goes on to its end, and a task created before
or after the block is not held to the box.

The box catches the `TaskDeferred` of a task that it deferred itself. The block ends there with
no exception, and `box.expired` is true after it. So a loop written in the block ends at the
deadline, and the code after the block reads `box.expired` to know why. Every other exception
passes the box, a deferral by another box or by the run's deadline among them. When one part of
a flow must end in time, and the steps after it must run however it went, put that part in a box
and write those steps after the block.

The run's deadline is the outermost box, the run's box: `deadline_s` in the run table, `[run]`,
or `contraagent run --deadline-s`. Boxes nest, and the earliest deadline counts.
`contraagent.time_box()` with no seconds gives the box the code is in, or, at the top level, the
run's box. Flow code does not enter the run's box, so a deferral by the run's deadline reaches
the code that awaits the task, which may catch `TaskDeferred`, write what it has, and return. A
deferred task is in `RunReport.deferred`, not in `failed`, so such a run is ok.
`contraagent docs TimeBox` gives the rest.

#### Clean-up past the run's deadline: shield boxes

The run's box has no block in flow code, so no code comes after it. Clean-up that must run past
the run's deadline goes in a shield box, `contraagent.time_box(seconds, shield=True)`:

::code{file="examples/deadline/flow.py" from="    async with contraagent.time_box(10 * 60, shield=True)" to="    return None"}

A task created in a shield box launches past the deadlines of the boxes outside it, the run's
included, until its own deadline, never later than the end of the run's grace window (`grace_s`
in the run table, 900 seconds). Past that end no task launches, and no box catches the deferral.
The queue orders a task of a shield box for its own box's deadline only, so clean-up does not go
first as the run's deadline nears. Here the flow reads the reviews and the run's box through one
`Arrivals`, cancels the reviews once the run's time is up, and writes the summary in a shield
box:

::code{file="examples/deadline/flow.py" from="async def reviews_until_the_deadline(" to="async def review_in_time("}

In a run with no `deadline_s`, the run's box has no deadline, an `Arrivals` passes over it, and
a shield box holds its tasks to its own deadline only.

#### How the deadlines are fixed

The operator chooses how every deadline of a run is fixed, in `[run] deadline_from` or with
`--deadline-from`; flow code does not choose it. Under `"invocation"`, the default, a resume has
the whole `deadline_s` again, and each box counts again from when the resume enters it. Under
`"run"`, the deadlines of the run's first invocation hold through every resume, and under
`"chain"` through every run of a [chain of runs](#resuming-from-another-run). A box's arrival in
an `Arrivals` is something the flow read, so a resume gives it at its recorded place, whatever
`deadline_from` says. `contraagent docs PipelineConfig.run_table` gives the keys.

Near a deadline the queue orders the box's tasks for it. From `slack_s` before the deadline (a
quarter of the box's seconds), the shortest remaining work goes first, and a task unlikely to
finish in time goes last. Such a task still starts when a slot is free, and is deferred only when
other tasks take every slot. The rows `slack`, `finish chance` and `late` of
[Concepts](concepts.md) say how the queue decides.

### Cancelling a task

Flow code cancels a task through what its task call returned: `pending.cancel(reason)`, with a
line of text that says why. Any task can be cancelled so. The run records the cancel before it
stops the task, and the monitor shows the task with its reason:

::code{file="examples/cancel/flow.py" from="async def review_security_first("}

A queued task leaves the queue. A running agent task has its launch stopped; a running Python
task runs to its end, for its function runs on a thread. A cancelled task ends with stop
`cancelled`: it is not retried, and it is no failure, so a run whose flow cancelled the losers of
a race is ok. Flow code that awaits it gets `TaskFailed` with the stop `cancelled`, and a top flow
call that lets that pass ends with a flow error.

By default a task runs to its end whatever happens to the flow call that created it. A task
called with `.options(cancel_unawaited=True)` is cancelled, for the reason `unawaited`, once the
flow call that created it returned or was closed and no flow call waits for it. That suits work
whose output nobody needs once nobody waits for it, such as several probes of one change, of
which the first blocking finding settles the review:

::code{file="examples/cancel/flow.py" from="async def run_probe("}

Only a flow call that waits counts. One that holds the task's `Pending` and waits for it later
does not: the task may be cancelled before that wait begins, and the wait then raises
`TaskFailed`. So a task call that a flow call returns to its caller unawaited takes no
`cancel_unawaited=True`. A flow call that raised cancels nothing it created, since its error may
be a bug that a resume after the fix runs past.

A cancel holds in every later invocation of the run, by the rule of
[What a resume does](#what-a-resume-does): the resume gives flow code the rows the task emitted
before the cancel, then the same cancel. A cancel made after the flow call received a failure or
a deferral holds in its invocation only, and a resume runs the task again. What the end of a run
stops is no cancel. `contraagent docs Pending.cancel` gives what a cancel stops, what it returns
and its errors.

### Checkpoints

A Python task may run again: a fresh attempt after an exception of its `retry_on`, a resume
after the run failed or was killed, and a run that resumes from the run. A piece of work it must
not do twice, or a value it must not draw twice (an id, a time, a resource it created), goes into
a checkpoint: `contraagent.checkpoint(name, fn)`. The first call calls `fn` and records the JSON
value it returns. Every later call of the name by a run of the task with the same fingerprint
returns that value from the record, and does not call `fn`:

::code{file="examples/checkpoint/flow.py" from="@python_task" to="async def reports("}

A change of the task's params, its definition or its outside state gives it another
fingerprint, and the next run calls `fn` again. A checkpoint whose `fn` only returns what holds
at that point marks a phase of the work, which a test of [the steps of a
run](testing.md#test-the-steps-of-a-run) aligns a model of the task with.
`contraagent docs checkpoint` gives the rest.

### Claims: one task at a time on a name

Tasks run together unless something keeps them apart: their kind and their unit lock nothing.
A task that must have something to itself while it runs, a topic's file or a heavy tool, claims
it by name: `claims=[...]` on its declaration. One task at a time holds a name, whatever its
kind; a task that claims nothing runs beside any other. A claim is a template, filled in when
the task is created: `{unit}`, `{kind}`, `{key}` and `{params.<name>}`, where a parameter that
holds a list gives one name per element.

::code{file="examples/claims/flow.py" from="style = agent_task(" to="lookup = agent_task("}

::code{file="examples/claims/flow.py" from="def topics("}

No two of `style`, `terms` and `merge` write one topic at once. `merge` claims both its topics,
so it waits while a write of either runs, and `triage` claims nothing and runs beside the writes.

The run table's `[run.claim_capacity]` lets more tasks hold a name, by the name or by an
`fnmatch` pattern that gives each name it matches a capacity of its own. A capacity may instead
be what one task needs of the host, a `PerTask` of `memory_mb` and `cores`. Tasks that each start
a local server of about 1.5 GB claim one name, and the host's free memory sets how many run at
once:

::code{file="examples/claims/flow.py" from="lookup = agent_task(" to="def topics("}

Give as `memory_mb` the most memory one task takes, its coding agent and every process it starts
included. `contraagent docs contraagent.config.PerTask` says how the queue measures the memory,
`contraagent docs PipelineConfig.run_table` how a capacity is chosen, and
`contraagent docs agent_task` when a claim raises. Tasks that would change the same files can
instead each work in [a directory of their own](#a-working-directory-of-its-own-git-worktrees)
and run at once. A claim then keeps apart what is not a file, such as the git commands that
change the one repository.

### Services: a server that the tasks of a claim share

Some tasks need a long-lived helper while they run: a worker service, a database, a local
server. A service is the helper a claim name stands for. `Pipeline(services=)` names it by the
claim name, and its value (`Service`) is a function of the name that returns a context manager:
entering it starts the service and gives its address, and exiting it stops the service.

::code{file="examples/services/flow.py" from="@contextlib.contextmanager" to="def topics("}

::code{file="examples/services/flow.py" from="def pipeline("}

The first task that claims the name starts the service, every task that claims it shares it,
as many at once as the name's claim capacity lets, and the run's end stops it. It runs in the
run's own process, so the end of a launch does not stop it. A Python task reaches it by
`contraagent.service_address(name)`, and an agent task's coding agent by the variable
`CONTRAAGENT_SERVICE_<NAME>`, which the role or the instructions name:

::code{file="examples/services/flow.py" from="@python_task(claims=" to="summarize = agent_task("}

::code{file="examples/services/flow.py" from="review = agent_task(" to="class _Lookup("}

A service is a function, so it is no argument of the command line: a pipeline with services is
checked and run from a program, as the example's `pipeline()` does. A start that raises fails the
tasks that claim the name, with stop `launch_failed`, for the rest of the run or until the run
table's `service_cooloff_s` has passed. A stub run and a replay start a service only for a task
that really runs. `contraagent docs Pipeline` gives the rules of `services`, and
`contraagent docs Service` those of the context manager. A
[scope](#around-each-attempt-scopes-enrichers-journal-columns) suits a helper of one attempt, and
a service one that the tasks of a claim share.

#### A helper that outlives each launch, restarted on request

A server that a coding agent starts with a command is stopped as its launch ends, as [the
processes of a launch](security.md#processes-and-files) say. A helper that later attempts and
other tasks use is therefore a service, which the run starts and stops. A task that finds the
helper broken asks flow code to restart it: an agent task asks a
[question](#rows-and-questions-a-task-sends), and flow code answers it with the output of a
Python task that calls `contraagent.restart_service(name)`. In the example, `build` claims the
cache server, and `restart_cache` restarts it:

::code{file="examples/restart/flow.py" from="class RestartCache(BaseModel):" to="class Build(BaseModel):"}

::code{file="examples/restart/flow.py" from="build = agent_task(" to="async def build_all("}

::code{file="examples/restart/flow.py" from="#: The directory the cache server serves" to="def pipeline("}

The task that restarts the service claims no name of the task that asks, which keeps its claim
while it waits. The restarted service may give another address, and the answer round of the
task that asked is given the new one. A service's stop reads why it stops with
`contraagent.service_stop_cause()`: `restart`, `run_end` or `interrupted`. So it can keep its
state for the start that follows a restart and clean up at the run's end, as the example's cache
server keeps its log through a restart. `contraagent docs restart_service` and
`contraagent docs service_stop_cause` give the rest.

### Large inputs: input files

A task call copies its params into the call file. A long text that one task wrote and another
reads would be copied too, and a coding agent cannot read a very long file in one step. A large
input goes to a task as an input file instead, `InputFile(path)`, a field of a params model or a
parameter of a Python task. The task is given the file's path and the SHA-256 of its content,
taken at the task call, and reads the file itself.

::code{file="examples/input_file/flow.py" from="class ReviewParams" to="draft = agent_task("}

::code{file="examples/input_file/flow.py" from="@python_task" to="async def reports("}

A task's output goes by its output file, `pending.input_file()`, once the flow has awaited the
task, and a file that is there before the run goes by its path. When the task is about to start,
the file must still have the content it had at the call, or the task is refused
(`invalid_input`), so a task that writes the file finishes before the task call that gives it.
The declaration decides whether a param is a value or a file, never the size of a value: a field
typed `str` always holds the text, and a field typed `InputFile` always holds a path and a hash.
A path given as a plain `str` puts only the path in the fingerprint, so a file with other content
at the same path would not run the task again. `contraagent docs InputFile` gives where the file
may be, what the params and the fingerprint hold, and the errors.

#### Files outside the working directory: input roots

A file outside the task's working directory, such as a data set in `/srv/corpus`, goes to a task
as a file of an input root. The run names each root and its directory,
`Pipeline(input_roots={"data": "/srv/corpus"})` or `contraagent run --input-root
data=/srv/corpus`, and the flow gives a file of it as `InputFile("2026/x.csv", root="data")`. The
records hold the root's name and the path under it, never the directory, so a resume or a replay
may point the root at another directory. `out` is the run's own root, its `out/` directory. To
give a task in a git worktree a file of the main tree, name the main tree as a root:
`input_roots={"repo": "."}`. `contraagent docs Pipeline` gives the rules of `input_roots`.

### Files a task changes

An agent task whose work is files in the working tree, beside its output, declares where with
`changes`: `Path.glob` patterns relative to the task's working directory, filled in as
`output_name` is. Each attempt's journal row then holds its changes, and the files a failed
attempt created are removed. A kind declared with `keep_failed_changes=True` leaves them in
place, as the evidence of why it failed, and the next attempt starts from the tree with them in
it.

::code{file="examples/changes/flow.py" from="study = agent_task(" to="def pipeline("}

A file is the change of the attempt that ran when it changed, so two tasks whose patterns may
cover one file never run at once: they conflict, and the queue starts neither while the other
runs or waits for an answer. Give each task a directory of its own, with `{unit}` in the pattern,
to let the tasks run together; `contraagent check` warns of the tasks that run one at a time for
this. A pattern that starts with `!` leaves out what it matches: `["**", "!.git/**",
"!**/__pycache__"]` is every file of the working directory but the version control directory and
the caches. `contraagent docs agent_task` gives the exact rules of `changes` and
`keep_failed_changes`.

### A working directory of its own: git worktrees

An agent task works in the run's working directory (`Pipeline(cwd=)`) unless its call options
name another: `implement.options(cwd=tree)(unit, change)`. Its coding agent, its validators, its
`changes` patterns and the relative paths of its input files are then of that directory. Where a
task works is not part of its fingerprint: a task whose result depends on the state of the tree
declares it with `outside_state=`, or takes the commit it starts from as a param.
`contraagent docs AgentTask.options` gives the rules of `cwd`.

Each unit's change can be made in a git worktree of its own, so that the units run at once
without touching one file, and is then merged into the branch that the run's working directory
has checked out. contraagent does not make the worktrees or merge them: the flow does, with
Python tasks.

::code{file="examples/worktrees/flow.py" from="def tree_of(" to="class Change("}

::code{file="examples/worktrees/flow.py" from="def resolved(" to="async def changes("}

- `contraagent run` starts in the repository, with a clean working tree, and the runs directory
  is ignored by git or outside the repository. A worktree holds only the files git tracks, so
  the `worktree` task also makes what the agents need that git does not track, such as `.env`,
  `.venv` or `node_modules`.
- The worktrees are outside the run's working directory. Inside it, the `changes` patterns of
  the tasks that work there would see them, and so would a recording.
- The checked-out branch moves only forward (`--ff-only`). A merge that conflicts stays in the
  unit's worktree, and `resolve` resolves it there, its validator reading that worktree.
- The git tasks claim `git`, so one runs at a time. They are declared `on_resume="run_again"`,
  and each does nothing when its work is already done, so a resume runs them again safely.
- A stub run and a replay play Python tasks unless they execute them: run the git tasks for real
  with `StubAgent(execute=["worktree", "land", "remove_worktree"])`, or `--execute`.

### A task that finds something missing

A task can find that it lacks something the run could provide: a document, a setting, the output
of another kind. Its output model says so in a field of its own, whose description tells the
agent what to put there, and the task still writes what it can:

::code{file="examples/missing/flow.py" from="class Review(" to="class Fetched("}

The flow reads the field at the `await` and acts on it. Here it runs the task that provides each
missing document and runs the review again with the documents it now has. The `while` loop ends
when nothing is missing or nothing new was found, and `max_passes` bounds it as any other loop:

::code{file="examples/missing/flow.py" from="def review_unit(" to="def reviews("}

What stays missing is not a failure: the task ended ok, and its output says what it lacks. The
flow logs each open item as a row of a [pipeline log](#a-pipelines-own-records), which a run
panel shows in the [monitor](monitor.md#your-own-views-panels):

::code{file="examples/missing/flow.py" from="def missing(" to="#: What"}

When only a person can provide the item, the run ends with the item open. To have a resume run
the task again once the item is there, declare the place the task reads it from with
`outside_state=` ([What a resume does](#what-a-resume-does)).

### A loop that stops when it stops improving

A loop that revises a draft until a critique finds nothing may never get there. Each pass costs
tasks, and after a few passes the draft often stays as good as it is. Such a loop needs three
ends: a measure that has not changed for a few passes, a largest number of passes, and a
deadline. Each one is plain flow code, and the loop returns the last draft whichever end it
reaches.

::code{file="examples/converge/flow.py" from="async def refine("}

- The measure is a value the flow computes from the outputs it receives, here the critique's
  `open_issues`, compared with the values of the passes before. A resume gives the flow the
  recorded outputs in the same order, so the loop stops at the same pass.
- The largest number of passes is the range of a `for` loop, which ends as any `for` loop does.
  A `while` loop under `max_passes` raises `TooManyPasses` past its bound, a flow error: a loop
  whose bound is part of its design takes a range, and `max_passes` stays the guard against a
  loop that never ends by mistake.
- The deadline is a time box. Past it, the box catches the deferral of the next critique or
  revision, and `refine` reads `box.expired` after the block. Under `deadline_from =
  "invocation"`, the default, a resume gives the box its whole `seconds` again, so a loop that
  stopped on its time box may go further on a resume.

Why the loop stopped is kept with `contraagent.save` in the pipeline document `refine-<unit>`,
not with `contraagent.log`: a resume runs the flow again from its start, so a logged row would be
appended once more on each resume, while `save` writes the same value in place of the old one.
After a run in which alpha's critiques find 5 open issues, then 2 three times,
`pipeline/refine-alpha.json` holds the following, and a resume leaves it the same:

```json
{"open_issues": [5, 2, 2, 2], "why": "flat"}
```

### Around each attempt: scopes, enrichers, journal columns

`Pipeline(scopes=, enrichers=, row_extras=)` hooks each attempt of a task, agent or Python. A
scope (`TaskScope`) is a function of the task that returns a context manager, entered around
each attempt. An enricher (`ResultEnricher`) sees the task before and the result after, and may
return the result with a `payload` added or `ok` and `stop` changed. `row_extras(result)` adds
columns to the journal row, which the monitor shows. Here an enricher names what each attempt
did to its topic:

::code{file="examples/changes/flow.py" from="write = agent_task(" to="def topics("}

Here a `severity` column comes from each review's output file:

::code{file="examples/runner/run.py" from="def severity_column(" to="def rest_past_80("}

Scopes and enrichers see every task; one for some tasks only tests `task.kind` or
`task.executor`. Here a scope starts a local index server for each attempt of one Python task
kind, and stops it after, so a fresh attempt gets a fresh server:

::code{file="examples/scopes/flow.py" from="@contextlib.contextmanager" to="def topics("}

`contraagent docs Pipeline` gives the rules of `scopes`, `enrichers` and `row_extras`.
`contraagent docs TaskScope` and `contraagent docs ResultEnricher` give those of each callback.

### The engine underneath

The parts under `Pipeline` work on their own, in `contraagent.engine`, and their docstrings
describe them: `Run` (a run's directory, its records and its resume), `AgentRunner` and
`RetryingRunner` (one agent task: input check, route, launch, checks, failover, retry),
`PythonTaskRunner`, `TaskAdapter` (what a domain says about its tasks), `WorkQueue` (the queue:
claims, caps, conflicts, retry, throttle, and the order by bottom level, priority and deadline),
`FlowDriver` (async flows over a `WorkQueue`), `RoutingPlan`, `Router` and `CredentialRests`
(routing, budgets, failover and rests), `run_until_valid`, `OutputContract` and `InputContract`
(files checked by schema and validators), and `CursorStore` (a resume cursor).
