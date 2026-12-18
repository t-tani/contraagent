# Tasks and flows

This page has two parts. The first, [What every flow uses](#what-every-flow-uses), explains
the tasks, the flow, the identity of a task call, how a run runs and resumes, the task
tables and the run table, a pipeline's own records, and the checks. A first flow needs only
its sections on agent tasks, Python tasks, the flow and running. The second part,
[Special cases](#special-cases), explains what a flow uses only when it needs it, one
section for each case. Each section of the second part rests on the first part only. The
[guide](guide.md#concepts-of-a-flow) lists the concepts of both parts with their names.

Every argument is in the docstrings of `agent_task`, `python_task` and `Pipeline`
(`help(contraagent.agent_task)`, `help(contraagent.python_task)`, `help(contraagent.Pipeline)`).

## What every flow uses

A flow declares its tasks, calls them, and receives their outputs. contraagent runs the
tasks, checks each output, and keeps the run's records, so that a resume does only the work
that is left.

### Agent tasks

An agent task's interface: what it takes (`params`, a pydantic model), what it
must leave behind (`output`: a model, or `str` for a text document) and the extra
checks its output must pass. Its implementation is a
role of a plugin, with the skills of any skill plugins it names
([plugins](plugins.md)). Where and how it runs, its budgets among them, is its kind's
task table: the config file's `[tasks.<kind>]`, over the defaults its declaration may give
as `table={...}`. The config file may change where and how it runs, never what it is.

::code{file="examples/demo/tasks.py" from="summarize = agent_task(" to="@python_task"}

A task's params model is a pydantic model of its own: each field is one param, and
its `Field(description=...)` tells the agent what the param is. The call file carries
the fields' values as JSON (`params`) and the model's JSON Schema beside them
(`params_json_schema`), so a description and a constraint (`ge=1`, a `Literal`) reach
the agent. Tasks that share fields share a base model, which each task's model
extends; a check across fields is a `model_validator` of the model.

::code{file="examples/demo/tasks.py" from="class SummarizeParams" to="def three_points"}

A task call passes the unit and an instance of the model:
`summarize(unit, SummarizeParams(prepared=prepared))`, or
`summarize(SummarizeParams(...))` for a task with no unit. The declaration is typed
`AgentTask[SummarizeParams, Summary]`, so a type checker (mypy, pyright) finds a
misspelled field, a value of another type, a required field left out and the model
of another task before anything runs, and a function that takes any task with its
params (`async def attempt[P: BaseModel, Out](task: AgentTask[P, Out], unit: str, params: P) -> Out`)
keeps both types. ty finds the same, except where it reads the model as pydantic's
lax mode does: a `str` for an `int` field passes, and so does any value for a field
whose type is a class, such as `InputFile`. The instance is of the model itself: one of a subclass carries
fields the model's JSON Schema does not describe, and raises `TypeError` at the call.
A task declared without `params=` takes no params: it is typed `AgentTask[None, Out]`,
called `tidy(unit)` or `tidy()`, and its params are `{}`; a call that gives it params
raises `TypeError`. A text output with an example,
`output=Annotated[str, Field(examples=[...])]`, is typed as `str`; an `Annotated`
around anything else raises `TypeError` where the task is declared.

`agent_task`'s arguments, and the topic that explains each (the docstring states
them all):

| Arguments | For | Topic |
|---|---|---|
| `output`, `params`, `validators` | what it takes and leaves behind (a model, `str`, or `Rows[Row]`), and the checks its output must pass | [Contracts](contracts.md) |
| `partial_on` | keeping what a launch wrote when the runner stopped it for its time | [Contracts](contracts.md#a-launch-stopped-for-its-time) |
| `output_from`, `unwrap`, `tools=()` | an output in the final message; a light launch | [Contracts](contracts.md) |
| `preserve`, `output_of` | filling in another task's file, and the parts to keep | [Contracts](contracts.md) |
| `plugin`, `role`, `instructions`, `skills_from`, `implementations` | its implementation | [Plugins](plugins.md) |
| `output_name` | where its output file is | "Flows that depend on results", below |
| `on_resume` | what a resume does with its tasks: skip a finished one and let a cut one go on from its rows (`"keep"`, the default), start a cut one over (`"start_over"`), or run it again (`"run_again"`) | "The flow" and "A task that starts again goes on from its rows", below |
| `claims` | one task at a time on a name, and the service a name stands for | "Claims" and "Services", below |
| `changes`, `keep_failed_changes` | the files it changes beside its output, and whether the files of a failed attempt stay | "Files a task changes", below |
| `emits` | the rows it emits while it runs | "Rows a task emits while it runs", below |
| `requires` | what its data may be sent under | [Routing](routing.md#credentials) |
| `table` | its kind's defaults for where it runs, its budgets and caps (`TaskTable`, the keys of `[tasks.<kind>]`), which the config outranks key by key; one task's credential, which its call options give (`.options(credential=)`), outranks the config | [Routing](routing.md), [Routing, Budgets](routing.md#budgets) |

A kind that no task table gives a budget runs on 50 turns and 600 seconds a launch, and
`contraagent check` names it, with how to give it its own. Its other keys, the
corrections (`max_corrections`) among them, have the defaults
[Routing](routing.md#budgets) and the docstring of `TaskTable` give.

### Python tasks

A function becomes a task with the same contract machinery: its return
annotation is its output contract, and a raised exception fails the task. A task
call calls it as the function is called, and a type checker checks the call
against the function's parameters (`PythonTask[P, Out]`). Its parameter named
`unit`, a string, takes the task's unit; a function without one makes tasks with
no unit (key `python:<kind>`). Every other parameter is a param, by its name, so
the function's parameters are named: a positional-only parameter, `*args` and
`**kwargs` raise `TypeError` where the task is declared, and so does an annotation
pydantic has no JSON Schema for. Its kind is the function's name, or the one
`@python_task(kind=...)` gives. Its arguments are JSON values,
copied at the task call, and its parameters' annotations are its input types: each
argument is checked and converted before the call (pydantic, lax mode), so a model
given to a model parameter arrives as the model, a list of dicts given to
`list[Model]` as a list of models, and `"3"` given to `int` as 3. An argument that
does not match refuses the task (`invalid_input`, the parameter named in its reason)
and the function is not called; an unannotated parameter takes the JSON as it is (a
model as a dict, a tuple as a list). It runs in this process, in its current
directory (a relative path it opens resolves there, not against `Pipeline(cwd=)`), and
has no budget: budgets cap coding-agent launches. Its kind's task table caps its rows and
the notices flow code sends it (`max_emitted`, `max_notices`, `max_notice_length`), and
nothing else. Every task shares that directory, so a
Python task has no `cwd` call option: a function that works in a directory of its own
takes the directory as a parameter. A step with a side effect (a
fetch, a write outside the run directory, a push) belongs in a Python task, not
in the flow's own body: a stub run plays Python tasks and runs flow code as it is
(see `testing`).

::code{file="examples/demo/tasks.py" from="@python_task" to="async def one_review("}

#### Retries

A Python task that talks to a server may fail for a reason a fresh attempt
cures: a dropped connection, a timeout. `retries` is the number of fresh
attempts after the first, and `retry_on` the exception classes that earn one;
any other exception fails the task at once, and so does an off-contract input
or output. Each attempt is a journal row of its own, with its attempt number
and its exception, as for an agent task, and waits `RetryingRunner`'s backoff
first. Declaring one without the other raises at the decorator.

A function that needs a server restores it itself, at its start: a fresh
attempt then finds the server running again. A server that the tasks of a claim
share can instead be a service of the run ("Services", below), which the runner
starts and stops.

::code{file="examples/retries/flow.py" from="@python_task(retries=2" to="summarize = agent_task("}

`retries` and `retry_on` say how a task runs, not what it produces, so they are
not part of its definition's digest: changing them does not run a finished task
again on a resume (as with `claims` and `on_resume`).

#### Partial results

A Python task whose server stays unavailable may still give the run something to
go on with: it returns `Partial(value, reason=...)`. `value` is its output as
usual, checked against its output schema and written to its output file;
`reason` says why it is partial, in one line. The task finishes ok with stop
`partial`, so the flow receives `value` as from any other result and later tasks
run on it. The flow cannot tell the two apart: the result and the journal row
carry the stop and the reason, and `RunReport.partial` lists such results.

A resume runs a task whose last result was `partial` again, and with it every
task that waits for it, directly or through others: their outputs were made from
the placeholder. Every other task a resume skips as usual. Annotate the function
`-> Out | Partial[Out]`; its output is `Out`.

::code{file="examples/partial/flow.py" from="@python_task" to="summarize = agent_task("}

A partial result is not a retry: for a failure a fresh attempt cures, use
`retries`; when the attempts run out, the exception fails the task. To end with a
placeholder instead, catch the exception and return `Partial`.

An agent task is partial when the runner stopped its launch for its time and what
it wrote passes its checks: `agent_task(partial_on=["timeout", "stalled"])`, in
[Contracts](contracts.md#a-launch-stopped-for-its-time).

### How a task ends

A result's `stop` says why: `completed`, `partial` (ok, part of the work: a Python
task's placeholder output, or what an agent task wrote before its launch was
stopped, its reason the launch's stop; a resume runs it again), `invalid_output` (still off-contract
after every correction round), `invalid_input` (nothing launched), a budget
(`timeout`, `max_turns`, `budget`), `rate_limited` with no hop left,
`cancelled` (cancelled by flow code, or called with `.options(cancel_unawaited=True)` and
waited for by no flow call any longer; see [Cancelling a task](#cancelling-a-task)), and the rest of
`contraagent.backends.Stop`, each with its meaning in its docstring.

### The flow

A flow is a function, with no decorator. A flow that gives a task another task's
output is an `async def` function: it awaits the output and passes the value on (see
[Flows that depend on results](#flows-that-depend-on-results)). A plain `def`
function is a flow too, for tasks that are independent of each other or ordered with
`after=` only. `Pipeline` tells one from the other by itself.

The demo's `docs_one_review` reviews each unit in a flow call of its own, then
writes one report over the units that got through:

::code{file="examples/demo/tasks.py" from="async def one_review(" to="async def review_loop("}

Calling a task inside a flow does not run it. It returns a `Pending`, a
reference to the task's future output:

- Awaited in an async flow, it gives the task's checked output. A task is given
  values: its params are copied as JSON at the call, so what the flow does with a
  value afterwards does not reach the task. An output the flow received is a value
  like any other, and so is a copy of it or a field of it.
- A `Pending` among the params of another task call, at any depth (in a list, a
  dict or a model), raises `TypeError` at that call, which says how to write it:
  await the task call and pass its output, or give the task call in
  `.options(after=[...])` for an order with no output passed on. A value that is
  not JSON (an object pydantic cannot turn into JSON, a NaN) raises `TypeError`
  there too. A field of a params model whose type is not `Any` refuses a `Pending`
  when the model is built, with pydantic's `ValidationError`; `contraagent run` and
  `contraagent check` add the same advice to its report.
- A task called and never awaited, never given in `after=` and never returned runs
  all the same, for its output file and its changes: it is an unawaited task, which
  the end of its top flow call lists (`flow_calls.jsonl` `unawaited`). That is
  information, not an error.
- A task's key, an order without data, a priority, a credential and cancellation
  are its call options, given by `task.options(...)` (see below).
- A call that the run could not make raises `TypeError` at the call, and
  `contraagent check` reports it at the flow's line: for a Python task a keyword
  its function has no parameter for, or a required parameter left out; for an agent
  task params that are no instance of its params model itself, params given to a
  task without a model or as keywords, and an instance whose fields no longer
  validate under the model (a value set after it was made); and for any task a
  call option given as a keyword of the call. A type checker finds most of them
  before the run.
- After the run, `pending.output` is the checked value.

### Flows that depend on results

A flow that waits for outputs is an `async def` function. It awaits a task call and
receives the task's checked output at the `await`, so what it creates next can
depend on it. The demo's `docs` reviews each unit's summary and revises it until the
review approves it, every unit at once, then one report joins them. A unit whose
summary could not be made (`zeta`) stops its own flow call there; the other units go
on, and the report joins the units that got through (see
[Failures](#failures-the-run-keeps-going)).

::code{file="examples/demo/tasks.py" from="def review_loop("}

- `await task(...)` receives the output: the model instance, the text (a `str`),
  the Python task's return value, or None for a task with no output. A task call
  returns `Pending[Out]`, and the `await` gives an `Out`, so a type checker knows
  the output's type.
- A task call does not wait. It queues the task and returns its `Pending` at once,
  so a helper function that only creates tasks can be a plain `def`. A task called
  and never awaited still runs; the flow call does not wait for it, and its top flow
  call lists it as unawaited once every flow call it started has ended.
- `await sub(...)`, for an `async def` function `sub` of flow code, runs `sub` in
  the same flow call, as any function call does. A coroutine that is never awaited
  (`sub(u)` without `await`) never runs: the run logs a warning line for it, and
  `contraagent check` reports it as an error.
- Work at the same time is plain asyncio; contraagent adds no functions of its
  own for it. `await asyncio.gather(a, b)` waits for every item and receives the
  outputs in order, each with its own type. An item may be a task call or a child
  flow, `sub(...)`: every asyncio Task that flow code starts is a flow call of its
  own, beside the others, and what it returns is its item.
  `asyncio.TaskGroup` and `asyncio.create_task` start flow calls in the same way.
- A received output is a value: the flow passes it on to another task as it passes
  any value, and the task is given a copy, made at the call. The second review is
  given the revision the flow received. A task call itself is never passed: its
  `Pending` among the params of another task call raises `TypeError`.
- A task that did not succeed raises `TaskFailed` at the `await` (`.stop`,
  `.key`, `.result`, and `.item`, the task call); a refused task too
  (`invalid_input`), and an output that no longer passes its checks
  (`invalid_output`). A task not launched by the deadline, or unlikely to finish
  before it while other tasks take every slot, raises `TaskDeferred`, which the time box that
  deferred the task catches. An exception that ends a child flow
  call is raised again at its parent's `await`. What a failure stops, and what
  goes on, is in [Failures](#failures-the-run-keeps-going).
- One failure is tolerated with `try`/`except` around its `await`. Without more
  arguments, `gather` raises the first failure as soon as it comes, and the other
  items go on running. To tolerate failures in a group, give
  `return_exceptions=True`: `gather` then waits for every item, and an item that
  failed is its exception. Inspect the items by position, as `analyse_bundle`
  does in [Flow calls, loops and layers](#flow-calls-loops-and-layers).
- Flow code depends on the order in which tasks finish only through
  `contraagent.arrivals`. A resume gives the flow the results of the tasks it skips in
  the order the first run recorded them, but a task that runs again finishes in its own
  time. A branch on `asyncio.as_completed`, on
  `asyncio.wait(..., return_when=FIRST_COMPLETED)` or on which exception `gather` raises
  first can then create other tasks, and a task given other params is a
  [divergence](#the-flow). A flow that decides by which task finished first reads them
  through `contraagent.arrivals`, which records that order: [Choosing by arrival
  order](#choosing-by-arrival-order) says what a resume does with it.
  `gather(..., return_exceptions=True)`, inspected by position, gives the same answer in
  every order.
- Cancelling a flow call does not cancel the tasks it created: they run to
  their end, and their results are in the run, unless their call options give
  `cancel_unawaited=True` ([Call options](#call-options)). A flow call is cancelled when a
  sibling in its `asyncio.TaskGroup` fails, when it waits for what can never come (see
  below), or when the run ends before it returns; `flow_calls.jsonl` records it `closed`.
- A task's output file is its kind's `output_name` under the run's `out/`: a
  path template with `{kind}`, `{unit}` and `{key}`, `{unit}` being the key for a
  task whose call options give one, so tasks of one kind and one unit with different keys
  write different files. The default is `{kind}/{unit}.json` (`.md` for a text
  output): `out/summarize/alpha.json`. `agent_task(output_name="reports/{unit}.json")`
  writes `out/reports/alpha.json`; `@python_task(output_name=...)` takes the same.
  An absolute path, a `..`, `.` or empty segment, or another field is refused
  where the task is declared.
- One output file has one writer. Two kinds whose templates name one file
  (`reports/{unit}.json` for both) raise `ValueError` when the flow reaches the
  second, and `Pipeline.check` reports it before a run, reachable kinds included;
  two tasks given one file (a template without `{unit}` or `{key}`) raise at the
  second task call. A task that fills in another kind's file names it with
  `output_of` (see [Contracts](contracts.md)).
- The same task called again in one flow call with no key in its call options is
  numbered: `review-beta`, `review-beta~2`, ..., with its output file
  (`out/review/beta~2.json`). Such a key created by two flow calls raises `ValueError`
  at the second: `.options(key=...)` tells them apart. A key given in the call options
  names one task, as [One key, one task](#one-key-one-task) says.
- A `while` loop of flow code is bounded by `max_passes`, or by its function's
  `@max_passes(n)` (see below).
- Every kind the flow's code reaches (see [Checking and testing](testing.md)) is
  routed, and probed by the preflight (`preflight="substitute"` or `"stop"`), before the first launch: a config
  problem refuses the run. A kind declared inside the flow's body is routed when
  its first task is created: a config problem raises at that task call.
- A kind is one definition and one `[tasks.<kind>]` table. The flow's code may
  reach two declarations of one kind (a function's default argument, replaced by
  its caller): only the one whose tasks are created is the kind's, and it is
  routed again as its first task is created when its `config` or `requires`
  differ from the one routed. Creating tasks of two declarations of one kind
  that differ (`AgentTask.differences`) raises `ValueError` at the second task
  call; two `agent_task` calls that declare it the same way are one kind.
- An exception in a flow before its first task is queued is raised by
  `Pipeline.run`; `contraagent run` prints it in one line, as `contraagent check`
  does, with the flow's file and line, and exits 1. After it, the tasks already queued still run, and the
  exception is in `RunReport.flow_errors`: `ok` is False and `contraagent run`
  exits 1. A top flow call closed because it waited for what nothing would
  answer is there too, and so is any flow call that raised an exception of its
  own, even one that its parent caught.

Flow code runs on an event loop of contraagent's own, on the thread of the event loop
that schedules every task. This loop has no clock, no threads and no I/O, so an
`await` that needs one of them raises `TypeError` at that line, and the message says
what to write instead. `asyncio.sleep(5)`, `asyncio.wait_for(..., timeout=5)` and
`asyncio.timeout(5)` need a clock. `asyncio.to_thread` and `run_in_executor` need a
thread. A socket, a subprocess, a file read through an async client and the async API
of another library need I/O. A future of another event loop raises asyncio's
`RuntimeError`. Waiting, polling and I/O belong in a Python task: the run records its
output, and a resume skips it. A deadline over part of a flow is a time box (see
[A deadline over part of a flow](#a-deadline-over-part-of-a-flow-time-boxes)).
`asyncio.sleep(0)` and `asyncio.timeout(None)` need no clock, and they work.

A flow waits for task calls and for flow calls, with `await`, `asyncio.gather` and
`asyncio.TaskGroup`. It does not use `asyncio.wait`, `asyncio.as_completed`,
`asyncio.shield`, `asyncio.Queue` or `asyncio.Event`. They run, but a branch on what
finished first can take another path on a resume that runs a task again, and an `Event` that no flow code sets
waits forever. A branch on what finished first goes through `contraagent.arrivals`, which records
the order. A branch that tolerates failures uses `gather(...,
return_exceptions=True)`, or a child flow call for each item. When a flow call still
waits while no task is queued or running and every other flow call waits too, what it
waits for can never come. The run then closes it at once: `flow_calls.jsonl` records it
`closed`, its error names the line where it waits, and a top flow call closed this
way is in `RunReport.flow_errors`. A task that waits for an answer is still queued, so no
flow call is closed while it waits: the run sends it an answer with no value when nothing else
would answer it, as [Questions nothing else answers](#questions-nothing-else-answers) says, so
that the task goes on to its result.

A step of flow code between two `await`s that takes more than a second is logged:
heavy work belongs in a Python task. The second counts flow code only, not what
contraagent does for a task call. Flow code does not start another run or event
loop: `Pipeline.run` and `asyncio.run` raise inside a flow. A resumed run runs the flow again from the
start and answers each skipped task with its output, so the flow must create the
same tasks for the same outputs: a random choice or the clock belongs in a Python
task too, as [What flow code keeps to](#what-flow-code-keeps-to) says.

The queue starts first the ready tasks with the longest work after them. In an
async flow that work is not queued yet, so it is estimated (a task's tail,
`contraagent.engine.JournalEstimates`): the median, over
tasks of the same kind created by the same functions in the same passes of
their loops (pass 3 and later counted as one), of the longest chain of wall
times that followed them. The samples come from the 10 most recent runs in the
same runs directory and from the run itself as its flow calls return, and only
from chains that ran to their end: a chain cut short by a failure, a deferral or
a flow error would be too short. A task's own duration is the median of its
kind's completed attempts, in this run once one has finished, else in the
recent runs. The order uses the median because a rare long launch does not move
it. The samples themselves are kept, the 100 most recent of each kind and of each
tail key, for the deadline below.

A task's `priority` (`summarize.options(priority=2)("alpha", params)`, a number, default 0)
orders tasks the queue would otherwise start in the order they were queued:
among ready tasks with equal work after them, the highest priority starts
first. It is a tie-breaker only. A task with longer work after it still starts
first, whatever the priorities; so does a task that has waited past
`overdue_s`, and near a deadline the time box's order (the shortest remaining
work first) comes before it too. A priority is not part
of the fingerprint: a resumed run that changes one skips the same tasks.
`plan.jsonl` records it.

Each task records where the flow created it (`plan.jsonl`: `flow`,
`created_from`, `flow_call`), and each flow call its start, with the frames of
its parent where the parent created it (`flow`), and its end
(`flow_calls.jsonl`); the docstring of `contraagent.engine.Run` lists the
files and `contraagent.Origin` the fields. A flow that does
not wait is flow call `0`, and its tasks have no `created_from`.
`contraagent check` runs an async flow to its first wait and checks the kinds
its code reaches (see [Checking and testing](testing.md)).

#### Loops and passes

A loop is a `for`, `async for` or `while` statement in flow code, named by its
first line. A pass is one iteration of one loop: 1 when the loop is entered, and
one more each time it goes back to its start (the end of its body, or
`continue`), whether or not that iteration created a task. Each frame of a
task's flow path lists the loops around its call site, outermost first, each
with its pass (`flow[].loops`: `{"line": 122, "pass": 1}, {"line": 125, "pass":
2}` is pass 2 of the inner loop in pass 1 of the outer one). A loop entered again
starts again at pass 1: an inner loop counts from 1 in each pass of the outer
one. Each flow call counts its own: two flow calls of one function do not share
passes. A loop in code outside the flow (the standard library, contraagent) is
not listed.

These are not passes:

- an attempt: a retry of one task;
- the `~n` of a key: the n-th task under one key in a flow call (`refine-u~3`
  may be pass 2 of an inner loop in pass 2 of the outer one);
- a comprehension: `await asyncio.gather(*[step(u) for u in units])` is a
  fan-out, its tasks in the passes of the loops around it, with no pass of their
  own.

`max_passes` (`[run] max_passes`, 10 by default)
bounds every `while` loop: a task call, or the start of a child flow call, in a
later pass raises `TooManyPasses`, which names the loop (`file:line`) and the
pass; for a child flow call the parent receives it at the `await`. A `for` or
`async for` loop has no limit: it ends with its iterable. A comprehension has none either.

Loops that converge at different speeds need different bounds. An `async def`
function decorated with `@max_passes(n)` gives each `while` loop of its own code
the bound `n`, in every call of it, in place of the run's value; every other loop
keeps the run's. The decorator returns the function itself, so the flow is still a
plain function, and `max_passes` is imported from `contraagent`. `analyse_file`, in
the next section, revises a column's reading at most 4 times whatever the run's
`max_passes` is. Two loops that need different bounds go in two
functions: one of them may run in the same flow call through `await`, since the
bound belongs to the function's code, not to the flow call. `TooManyPasses` names
the function whose bound the loop passed. `@max_passes` on a function that is not
an `async def` function, or that has no `while` loop, raises `TypeError` where it is
declared.

Passes are counted from the loops' back edges as the flow runs
(`sys.monitoring`), about 1 µs each time flow
code goes back to the start of a loop. When the two monitoring tool ids it can
use (3 and 4) are both taken, `pass` is null and no loop is bounded.

#### Flow calls, loops and layers

A child flow that a flow gives to `asyncio.gather`, `asyncio.TaskGroup` or
`asyncio.create_task` runs as its own flow call, so flows nest to any depth, with
loops inside loops. A flow call's id is its parent's and a number: `0.1`, `0.1.2`,
the n-th asyncio Task its parent created, counted from 1. The numbers follow the order
of creation, not the order of finishing, so the same flow code gives the same ids in
every run. Every Task takes a number, also the one asyncio makes around each task
call given to `asyncio.gather`, but `flow_calls.jsonl` and the monitor show a flow
call only once it creates a task or a flow call, or ends with an error of its own. A
task's `TaskFailed` or `TaskDeferred` that only passes through a flow call is no
error of its own: the task's record already says it. A Task that only waits for a
task already created leaves no record, so the ids on record may skip numbers:
`analyse_bundle` gathers two `classify` task calls first, and its `analyse_file`
flow calls are then `0.1.3` and `0.1.4`.

`examples/analysis/flow.py` has three layers: `analyse` gathers one
`analyse_bundle` per bundle; each `analyse_bundle` fans out a `classify` per file (a
group sized by what `unpack` returned), leaves out a file whose `classify` failed,
and gathers one `analyse_file` per data file; each `analyse_file` picks its parser
by the file's format (a kind chosen on a result, both reachable), then loops over
the top columns and, inside that, revises each until `verify` accepts it.

::code{file="examples/analysis/flow.py" from="@max_passes(4)" to="def analyse_bundle("}

::code{file="examples/analysis/flow.py" from="def analyse_bundle(" to="def analyse("}

::code{file="examples/analysis/flow.py" from="def analyse("}

The parsers claim `heavy` (`claims=["heavy"]`), so one runs at a time. The monitor draws each flow call as a node that opens its own
layer, and the nodes a loop created in a box (a nested loop is a box inside it).

### Failures: the run keeps going

A run does not stop at a failure. A task that did not succeed, after its retries,
failover hops, correction rounds and `partial_on`, raises `TaskFailed` at each
`await` of it, and that stops only the code that needs its output:

- the flow call that awaits it, from that `await` on, unless its code catches the
  exception;
- each parent that awaits that flow call, with `await`, with `asyncio.gather`
  without `return_exceptions`, or through `asyncio.TaskGroup`, from that `await` on,
  and the parents above it by the same rule.

Nothing else stops. Every other flow call goes on and creates its tasks; `gather`
does not cancel its other items when it raises. A task already queued or running
runs to its end, and its result is in the run. A flow call goes on when its parent
ends, whether the parent returned or raised, and the run waits for every flow call.
The run ends when no task is queued or running and every flow call has ended. Its
`RunReport.ok` is False when a task failed or there is a flow error. A resume then
skips every task that succeeded and runs the failed tasks again, and the code that
waited for them goes on from there.

A failure stops the rest of its own flow call, also the work that does not need the
failed output. So a flow gives each unit a flow call of its own, an `async def`
function for one unit, and gathers them with `return_exceptions=True`: a unit that
failed stops there, and its item is the exception. The demo's `docs` above does this,
and so does the review example:

::code{file="examples/review/flow.py" from="def docs(" to="def publish("}

`return_exceptions=True` makes every exception an item, an exception of flow
code's own too (`TooManyPasses`, a bug). A task's failure is an outcome to tolerate:
the run is not ok only because the task failed. An exception of flow code's own is
not: it is a flow error wherever it is caught, listed in `RunReport.flow_errors` for
the flow call it started in, and the run is not ok. The other units still go on.

When the work is all or nothing, the flow says so with `asyncio.TaskGroup`. The first
failure in the group cancels its other flow calls (recorded `closed`), and the group
raises an `ExceptionGroup` at the end of its `async with`. The tasks those flow calls
created still run to their end, and a resume skips them.

::code{file="examples/review/flow.py" from="def publish("}

A flow call that raised records where and why it stopped, in `FlowCall.raised_at` and
`FlowCall.raised_by`, at the end of its `flow_calls.jsonl` record and in the monitor.
`raised_at` is the frame where the exception left the flow call's own code: mostly
the line of the `await` that failed, or for a parent, the line where it awaits the
child. An exception raised in a function that is not `async def`, such as a helper
or a library, is at the line of the flow code that called the function. `raised_by` is the key of the failed task the exception is (`TaskFailed.key`,
the first one in an exception group), the same in every flow call it passes through;
it is null for an exception of flow code's own. `contraagent run` prints the place of
each flow error.

### Call options

A task call takes the task's params, and nothing else. The words that say how the
task is run are its call options: `task.options(...)` returns the same task with
them, and calling what it returns is the task call, as in
`summarize.options(key="summary-short", priority=2)("alpha", params)`.

`options` takes each option as a keyword, and an option it is not given keeps the
value it had, so `summarize.options(priority=2).options(key="k")` has both. None
given as `key`, `credential` or `cwd` clears it: the key is `<kind>-<unit>` again, the
credential is the kind's, and the working directory is the run's. The task
it returns has the same declaration: one kind, one digest, one `[tasks.<kind>]`
table. Its type is the task's own (`AgentTask[SummarizeParams, Summary]` stays
`AgentTask[SummarizeParams, Summary]`), so a function that takes a task and calls it
with a key keeps the params and output types too.
Each option is checked where `options` is given; one that is wrong raises
`TypeError` there.

- `key` names the task in place of `<kind>-<unit>`, and its output file in place of
  the unit (see below). Two tasks of one kind on one unit with different keys are
  two tasks with two files.
- `after` is a list of tasks, each a task call's `Pending` or a task's key: the task
  starts after them, with no output passed on. They are not part of its fingerprint:
  a task that reads what they changed in the working tree declares that state with
  `outside_state=` (see below).
- `priority` breaks ties in the queue, higher first (see below).
- `credential` (an agent task's) names the `[credentials.<name>]` that task runs as
  on every route of its kind, in place of the kind's own; how it ranks, fails over
  and rests is in [Routing](routing.md#a-task-calls-credential). A Python task runs
  no coding agent, so it has no credential, and its `options` does not take one.
- `cancel_unawaited=True` cancels the task once no flow call waits for it any longer (see
  below). Any task can be cancelled with `pending.cancel(reason)`, with this option or
  without it.
- `cwd` (an agent task's) is the task's working directory in place of the run's
  (`Pipeline(cwd=)`): a path relative to the run's working directory, or an absolute
  one. See [A working directory of its own](#a-working-directory-of-its-own-git-worktrees).

A params field or a Python task's parameter may have the name of an option
(`key`, `priority`): it is a param like any other. A call option given as a keyword
of an agent task's call, or of a Python task's call to a function without such a
parameter, raises `TypeError` that names `options`. Only `key` is part of the
fingerprint.

By default a task runs to its end whatever happens to the flow call that created
it, as a task nothing awaits does: its result is in the run and in the journal, and a
resume uses its output. A flow call is closed when a sibling in its
`asyncio.TaskGroup` fails, when it waits for what can never come, when flow code cancels its asyncio Task, or when
the run ends before it returns. A task called with `.options(cancel_unawaited=True)` is cancelled once the flow call that
created it returned or was closed and no flow call waits for it, for the reason
`unawaited`, as a [cancel of flow code](#cancelling-a-task) is. A flow call that raised
cancels nothing it created: its error may be a bug of the flow code, and a resume after the
fix then uses those tasks' results. A queued one is not launched. One that waits for an answer ends its attempt
without a launch, as [Waiting for an answer](#waiting-for-an-answer) says. A running agent task has its launch
stopped within a second, and no other hop, correction round or attempt of it
launches; a backend that does not run its process through contraagent's
`run_process` cannot be stopped, and its result is kept when it returns. A running
Python task runs to its end and keeps its result: its function runs on a thread,
which cannot be stopped. A cancelled task ends with stop `cancelled`: not ok, not
retried, and not a failure (`RunReport.cancelled`, never `RunReport.failed`). The
report counts it on its own, never as done or ok (`summary["cancelled"]`), and a cancel
does not make the run fail: a run whose flow cancelled the losers of a race is ok.
Flow code that awaits a cancelled task gets `TaskFailed`, and a top flow call that lets
it pass ends with a flow error, which does make the run fail. The files a cancelled
task created under its `changes` patterns are removed as those of a failed attempt
are. A resume does not start it again, unless the flow call that made the cancel had
received a result that a resume redoes, as [What a resume runs again](#what-a-resume-runs-again)
says. What the end of a run stops is no cancel: a task that no flow call waits for as the
run ends is not cancelled, and a resume runs it.

Cancellation is for work whose output is no longer needed when nobody waits for
it: several probes of one change, of which the first blocking finding settles the
review. Only a flow call that waits counts. One that holds the task's call and
waits for it later does not: when the flow call that created the task returns or is
closed before that wait begins, the task is cancelled, and the wait raises `TaskFailed`.
So a task call that a flow call returns to its caller unawaited takes no
`cancel_unawaited=True`.

::code{file="examples/cancel/flow.py" from="async def run_probe("}

#### One key, one task

A key given in the call options (`.options(key=...)`) names one task in an invocation. The
first call with the key creates the task under the key itself. A later call with the key,
in any flow call, gives that task's `Pending` and creates no task. The call must be the
same: the same declaration and unit, the same params, compared as the JSON the fingerprint
holds, so a Python task's default given or left out is the same, the same keys in `after`,
and the same `priority`, `credential`, `cancel_unawaited` and `cwd`. Another call with that
key raises `ValueError`, which names what differs; so does a call whose key is that of a
task a call without a key created. A flow that decides which work to start from what it
reads, such as the orders of a leading agent's emitted rows, may name the same work twice:
the agent repeats an order, or a resume recomputes what is left to start. A key made of
the work's own name makes the two calls one task.

A call with no key creates a new task each time: a second call of one kind and unit in a
flow call creates the task `<kind>-<unit>~2`, which a loop of passes needs.

::code{file="examples/orders/flow.py" from="async def run_orders("}

One key then stands for one launch: the two calls give one task, one launch and one
journal row. A resume runs the flow again from its start, so the first call of the key in
the resume creates the task again, which the resume skips when it finished, and every
later call gives it.

### Running a flow

`contraagent run <file.py>:<flow> --config ... --kwargs '{...}'` runs a flow from
the command line, with the arguments `contraagent check` takes, and exits 1 when a
task or the flow failed. A program calls `Pipeline.run`, which returns a
`RunReport`. Async code (an `async def` function, a notebook) calls
`await Pipeline.run_async(...)` instead: it schedules the run's tasks on the running
event loop, runs the flow from there, and returns the same report, and `Pipeline.run`
raises `RuntimeError` there. One event loop runs one run at a time: a second
`run_async` on a loop that runs one raises an error. The `RunReport` holds `ok`, `failed`, `deferred`, the results by task key,
`flow_errors`, and `value`, whatever the flow returned (a `Pending` in it reads its
task's output); its docstring lists every field. A deferred task (not launched: past
a deadline, on a resting credential, or after the run spent its run spend cap) is in `deferred`, with its cause, and is no
failure: `ok` holds when no task failed and there is no flow error (see
[Failures](#failures-the-run-keeps-going)). A `TaskDeferred` the
flow does not catch ends the flow without its value, so it is a flow error and `ok`
is False.

A flow that creates tasks from results, such as a task for each row another task emits,
creates as many tasks as the results hold, so a task's spend cap (`max_spend_usd`) does not
bound what the run costs. `max_run_spend_usd` in the run table, `[run]`,
does: it caps what every launch of the run costs together, across its resumes, the
[run spend cap](routing.md#budgets). Each launch waits for the money it may need while other
launches hold it. Once the run has spent its cap, every task not yet run is deferred, Python tasks too, with
the cause `run_spend`, and the flow receives `TaskDeferred` at its `await`, as for a
deadline. A resume counts what the earlier invocations spent, and runs the deferred tasks
when it is given a larger cap or none. Under a run spend cap, every kind that runs on a
metered credential needs a `max_spend_usd` or a `max_budget_usd`. A launch round on one whose
coding agent reported no cost has an [unknown cost](concepts.md), not a cost of 0: both caps
charge it the most it could cost, its cost cap and its reservation.

The cost a run's records hold is money: what the credential is charged. On a metered
credential (an API key, a gateway, a cloud account) it is what the coding agent reported; on a
flat-rate login (a subscription) it is 0, and the caps of money do not hold there
([Budgets](routing.md#budgets)). A launch's cost holds its subagents', and is unknown when any
part is. A total over rounds, hops, attempts, tasks or the run (`LaunchResult.cost_usd`,
`Hop.cost_usd`, a journal row's `cost_usd`, `RunReport.summary`) holds the costs reported, and
`cost_unknown` counts the launch rounds that reported none: with any, the total is a lower
bound of what the run cost. What Claude Code, omp and pi report on a login at their list prices
is the launch's list-price estimate, summed apart in `list_price_usd` beside each of those
costs: what the work would have cost on a key, never money the run spent.

A run id is a file name on every operating system, so that a pipeline written on
Linux also runs on Windows. It holds no `/`, `\`, `<`, `>`, `:`, `"`, `|`, `?`, `*`
or control character, no leading `.`, no `..` and no trailing `.` or space, and it
is no Windows device name such as `CON` or `NUL`. Any other run id is refused with
ValueError on every system. The default run id is the flow's name with each
character but a letter, a digit, `-`, `_` and `.` turned into `_`, so a lambda
runs as `_lambda_`.

A program gives the run id and the resume to `Pipeline.run`, as
`examples/runner/run.py` does with the `--run-id` and `--resume` it takes:

::code{file="examples/runner/run.py" from="    runs_dir = Path(args.runs_dir)" to="    for key, result"}

`contraagent run` takes the flow's arguments, the config, an agent or model override,
the run id, the resume (`--resume`, `--resume-from`), the preflight, the run's deadline and
the stub, record and replay options. A `Pipeline` argument that is a function or an object
(`row_extras`, `quota_rule`, `scopes`, `enrichers`, `services`, `backends`, `progress`), and
`env`, `cwd` and a credential override, need a program like this one; its docstring lists
them. The settings of the whole run, such as how many tasks run at once, are the config's
[run table](routing.md#the-run-table), `[run]`, for the command line and a program alike.

A run that is stopped stops its agents. Each agent runs in a session of its own, so
a terminal's Ctrl-C does not reach it: `Pipeline.run` (on the main thread) stops the
agents on SIGTERM and SIGINT before the process ends. A process killed outright
(SIGKILL, out of memory) runs nothing, so a watchdog process, started with the
first agent, stops the agents still running once that process is gone, and a resume
of the run stops the agents that its in-flight markers name, and waits until none is
left, before it starts a task. A run that resumes from another (`resume_from`) does the
same with the in-flight markers of the other run. A task whose launch on a worker lost its connection
starts again only once [that worker has stopped the launch](workers.md#what-goes-to-the-worker-and-what-comes-back).

### What a resume does

A run id that already holds a run is refused (`RunExists`) unless it is resumed
(`resume=True`, `--resume`). Another run id starts a new run. A resume runs the flow again
from its start, by one rule:

- What the flow read in the earlier invocations, the resume gives it again from the run's
  records, in the order the flow read it.
- What an invocation left unfinished, the resume does again.
- The flow's own instructions are matched with the records by their ids, and an instruction
  that the records hold is not given again: a task call by its key, a notice by its id, a
  time box and an `Arrivals` by their flow call and number.

The flow read these, and a resume gives them from the records:

| What the flow read | What the resume gives |
|---|---|
| the result of a task that ended ok | the output the run recorded: the resume skips the task while its fingerprint is the same and its output still reads under its output schema ([below](#what-a-resume-compares-the-fingerprint)) |
| the rows and the questions a task sent while it ran | the recorded rows and questions, in the order the task sent them, before its result ([Lives across attempts and resumes](#lives-across-attempts-and-resumes)) |
| the outcome of a notice | the outcome that the task's recorded life gave the notice ([Notices from flow code](#notices-from-flow-code)) |
| the order in which items reached an `Arrivals` | each recorded item at its place, while the items can come from the record ([The record of an arrival order](#the-record-of-an-arrival-order)) |
| the arrival of a time box's deadline in an `Arrivals` | the arrival at its recorded place ([Deadlines](#deadlines)) |
| a checkpoint's value | the recorded value, to the Python task, which does not call the function again ([Checkpoints](#checkpoints)) |

An invocation left these unfinished, and a resume does them again:

- a task that failed, and a task that was deferred;
- a task whose result was partial, and every task that waits for it, directly or through
  others ([Partial results](#partial-results));
- an attempt that the end of the invocation cut;
- a cancel that a flow call made after it had received one of the results above, as
  [What a resume runs again](#what-a-resume-runs-again) says.

A deferred task is not the arrival of a deadline. A deferred task never launched, and the
resume launches it when it can. The arrival of a box's deadline is something the flow read,
and the resume gives it again at the same place: a flow that cancelled the rest of its
reviews once the run's deadline arrived keeps them cancelled on the resume.

A kind steps out of the rule with `on_resume`, an argument of its declaration (`agent_task`,
`@python_task`):

| `on_resume` | What a resume does with the kind's tasks |
|---|---|
| `"keep"`, the default | skips a task that an earlier attempt finished, by the rule; a task that runs again goes on from the rows of its last life ([Lives across attempts and resumes](#lives-across-attempts-and-resumes)) |
| `"start_over"` | as `"keep"`, but a task that runs again starts over, in a life with no rows |
| `"run_again"` | runs each task of the kind again, whatever an earlier attempt did |

A task can read state that is outside its params, and a resume does not see that state
change. Its declaration names that state with `outside_state=` ([What a resume runs again](#what-a-resume-runs-again)),
and the fingerprint then covers it. `contraagent check` reports flow code that reads a value
a resume cannot give again, such as the clock ([What flow code keeps to](#what-flow-code-keeps-to)).

#### What a resume compares: the fingerprint

A run id that already holds a run is refused (`RunExists`) unless it is resumed
(`resume=True`, `--resume`): the flow runs again, and every task whose key's last
journal row is ok with the same fingerprint is skipped, its output read from the
run directory. Another run id starts a new run. A run whose journal, `run.json` or spend log
[cannot be read](#when-a-record-cannot-be-read-or-written), or whose spend log cannot take the
charges of the launches the end of an earlier invocation cut, is not resumed and not
started again. A run directory a newer
contraagent wrote, of a run format this one does not read (`run.json` `format`), is
not resumed (`RunFormatError`; [Compatibility](compatibility.md#run-formats-and-schemas)). A task's fingerprint is a digest
of what it is given and what it observes:

- its kind, unit and key;
- its params, as the JSON the task call copied: an output it was given is part of
  them, by its content; an agent task's params model fills in its defaults, and a
  Python task's function's defaults are filled in, so a call that gives a default
  and one that leaves it out have one fingerprint;
- its definition: for an agent task, its instructions, its role file's content,
  the skills of its plugin and of each plugin of its `skills_from`, its output
  schema, its validators and its params schema; for a Python task, its function's
  source, its output schema and its validators;
- for a task that fills in another task's file (`output_of`), the content of
  that file as it was when the task was about to start;
- its outside state, when it declares one (below).

The journal row of each attempt keeps a digest of each of these parts beside the
fingerprint (`fingerprint_parts`): `definition`, `params`, `outside` and
`output_of`.

A changed parameter or an edited instruction, role file or function runs its task
again. A task given another task's output runs again only when that output
changed: a task that ran again and wrote the same output leaves the tasks given it
skipped, and one that wrote another output runs them again, since the flow receives
the new output and passes it on. A task it waits for with `after=` is not part of
the fingerprint, and neither is where its params came from: a task that reads what
another task changed in the working tree declares that state with `outside_state=`
(below), and then runs again when the state changed. The functions that call the
tasks, their names and lines are not part of it: renaming a function of the flow
runs nothing again.

Where a task's params came from is recorded beside the fingerprint, and never
changes what a resume skips. A task is given from the tasks whose outputs had reached
the flow call that created it and are among its params: `plan.jsonl` `given_from`. The
outputs that reached a flow call are those it awaited, those its parent had received
when it created the flow call, and those that had reached the flow calls whose end it
awaited (directly, through `asyncio.gather` or an `asyncio.TaskGroup`); so a value passed
down as an argument or returned by a child counts, and an equal output of another
unit's flow call, or of a child it never awaited, does not. Several equal outputs that reached it
are all named. A value of the params, at any depth, counts when its JSON is that of a
whole output, or of one whole row of an output that is a list (a Rows). A copy of an
output counts as the output. A field or a text taken out of an output, or a value built
from it, does not: the task's created from still shows which results it came after.

#### What a resume runs again

A resume skips a task only when its output still reads under its output schema.
An output file that no longer does (one edited by hand into another shape) runs
its task again, and its journal row's `rerun` says so.

A task that was running when the run's process ended has no journal row of that
attempt, and its output file may hold what the attempt wrote before it ended. A
resume runs such a task again, also when an earlier attempt of it finished with the
same fingerprint: the run keeps a marker of each running task, and a marker that is
still there with no journal row since says the attempt did not finish. A marker that
does not read still names its task, which then runs again. The marker stays until an
attempt of the task finishes: a resume that defers the task, or that does not reach
it, leaves the task to the next resume to run again.

A resume runs again the work an invocation left unfinished: a task that failed, that
was deferred or whose result was partial, an attempt the end of the invocation cut,
and each task declared `on_resume="run_again"`. A cancel follows the same rule, whether
flow code made it (`pending.cancel(reason)`) or the run did (`cancel_unawaited=True`). A
cancel that a flow call made after it had received the result of such work holds in that
invocation only, and a resume runs the cancelled task again; a task whose cancel a resume
runs again counts as such work too. Every other cancel holds in every later invocation,
and a resume gives flow code the same cancel. A flow call has received the results it
awaited, those its parent had received when it created it, and those that had reached
the flow calls whose end it awaited; a flow call that an `asyncio.TaskGroup` closes has
received what made the group close. The flow call that makes a cancel of flow code is
the one whose code calls `cancel`; those that make a `cancel_unawaited=True` cancel created
the task or waited for it. So a time box that deferred a task, or a task that failed,
makes every later cancel of the flow calls it reached one that a resume runs again: the
next invocation may have the time, or the task may then end ok. `cancels.jsonl` records
which of the two a cancel is (`cause`: `flow` holds, `redone` runs again), and the
monitor shows a cancel that a resume runs again beside its reason
(`PlanNode.cancelled_cause`).

A task that fills in another task's file (`output_of`) left its own output in the
file, so a resume cannot see in the file what the task found there. The journal
row keeps both digests, the file as the task found it (`fingerprint_parts`
`output_of`) and as the task left it (`output_of_after`), and the file's path
(`output_of_file`). A resume skips the task when the file is as the task left it,
or as a task after it that fills the same file in left it. A file changed by hand,
or written again by a task before it that ran again, runs again every task after
its writer that fills it in.

A resume gives the flow the results of the tasks it skips one at a time, in the
order the journal recorded them, so flow code that depends on the order in which
its tasks finish takes the path it took. A task that runs again finishes when it
finishes, and its result comes after them.

A final step that reports or publishes the state of the work (a site, statistics,
a commit) often takes nothing from the tasks before it: it reads the working tree.
Its fingerprint does not change when they run again, so a resume would skip it.
`on_resume="run_again"` on its declaration (`agent_task`, `@python_task`) makes a
resume run it again whatever an earlier attempt did. A task that takes the output
of a task that ran again needs no such declaration: its fingerprint already changes.

A task can also read state that is not in its params or its inputs: a state file
the pipeline keeps, files another process wrote, a file its instructions tell the
agent to read. A resume does not see that state change, and would skip the task
with an output made from the old state. Its declaration gives `outside_state=`, a
function of the task's unit and params that returns that state as a JSON value,
and the task's fingerprint covers the value. In the example, both tasks read a
backlog file, and the function returns the file's digest:

::code{file="examples/outside/flow.py" from="BACKLOG = " to="class OpenItems"}

::code{file="examples/outside/flow.py" from="@python_task(outside_state" to="def topics("}

- The function is called when the task is about to start, once every task it waits
  for finished, with its unit and its params as JSON (the call file's `params`). So
  it sees what those tasks wrote, and a resume compares the state as it is then. A
  relative path is relative to the pipeline's process, as in the task itself.
- It returns any JSON value: a digest, a version, a list or a dict of them, a pydantic
  model. A digest stands for a file of any size; `hashlib.file_digest` reads it in
  blocks. A file that is missing is a state too: return a value for it (an empty
  string), so the task runs again once the file appears.
- A function that raises, or that returns what is not JSON, refuses the task
  (`invalid_input`, its reason the exception), and the tasks that wait for it do not
  start. `contraagent check` calls it for every task whose params are known before the
  run and reports the same.
- A task given the output of one with outside state runs again when that output
  changed, as for any output it is given. A task that only waits for it (`after=`)
  does not run again with it, unless it declares outside state of its own.
- A file the task itself writes is no outside state: its digest changes with every
  run, so the task would run again on every resume. `on_resume="run_again"` and
  `outside_state` do not go together.
- A recording keeps the digest of the outside state, not the state: a replay calls
  the function in its own working directory, and plays a recording made with another
  outside state all the same, its result's reason saying so.

When a resume runs a task again that an earlier attempt finished, its journal row
says why in `rerun` (`its outside state changed`, `its last result was partial`,
...), the start line of the log says so too, and the monitor shows it on the task.
A changed fingerprint names each part that changed: `its fingerprint changed: its
definition`, `its fingerprint changed: its params`.

A task whose params changed although every task it was given from or was created
from was skipped, and whose input files did not change, is a **divergence**: the
flow gave other params for the same outputs. The flow's code reads a clock, randomness or outside state, or the
code itself changed. The task runs again with `rerun` `divergence: ...`, and the
run logs a warning, `[resume] <key>: divergence: ...`. Its fingerprint keeps a
wrong output from being used: a divergence costs a run of the task, not a wrong
result.

#### What flow code keeps to

A resume runs the flow again from its start, and each task it skips gives the flow the
output the run recorded. The flow takes the path the run took only when it decides by what
the run gives it: the outputs of its task calls and flow calls, the rows and questions of
its tasks, the order of an `Arrivals`, a deadline, and the flow's own arguments. A value
that flow code reads from anywhere else may differ on a resume. The flow may then create
other tasks, which run again, or wait for what never comes.

`contraagent check` reports each call in flow code that reads such a value, with its file and
line. It recognises these calls of the standard library:

| What the call reads | The calls | What flow code does instead |
|---|---|---|
| `clock` | `time.time`, `time.monotonic`, `time.perf_counter` and the other clocks of `time`, `time.localtime`, `time.gmtime`, `time.ctime`, `datetime.datetime.now`, `utcnow` and `today`, `datetime.date.today` | waits for a time through a time box (`contraagent.time_box`), and takes a time to record from a Python task |
| `file` | `open`, `io.open`, `os.open`, `os.listdir`, `os.scandir`, `os.walk`, `os.stat`, `os.lstat`, `os.access`, `os.readlink`, the tests and sizes and times of `os.path`, `glob.glob`, `glob.iglob`, and the methods of `pathlib.Path` that read: `read_text`, `read_bytes`, `open`, `exists`, `is_file`, `is_dir`, `iterdir`, `glob`, `rglob`, `stat` | reads the file in a Python task and awaits its output, or gives the file to a task as an `InputFile` |
| `environment` | `os.environ`, `os.environb`, `os.getenv`, `os.getenvb` | reads it in a Python task, or takes it as an argument of the flow |
| `randomness` | the functions of `random`, `random.SystemRandom`, `secrets`, `os.urandom`, `os.getrandom`, `uuid.uuid1`, `uuid.uuid4` | chooses in a Python task, or with `random.Random(seed)` of a seed the flow is given |
| `sleep` | `asyncio.sleep`, but `asyncio.sleep(0)`; `time.sleep` | waits for a deadline, or gives the work a time box |
| `thread` | `threading.Thread`, `threading.Timer`, `concurrent.futures.ThreadPoolExecutor` and `ProcessPoolExecutor`, `asyncio.to_thread` | runs the work in a Python task |

The check looks at the flow and at each function of flow code that the flow reaches, as it
finds the [reachable kinds](concepts.md) of an async flow: the functions that its code
names, those of its closure and of its default arguments, the methods of its classes, the
function that a decorator wraps (through `__wrapped__`, which `functools.wraps`,
`functools.cache` and `contextlib.contextmanager` set), and the code nested in each, such as
lambdas, comprehensions and inner functions. It also looks at each function of flow code that
this code names but the flow does not reach otherwise, such as a function that it imports
inside a function, or a method that it calls on a value of a known type.

It resolves each name as the code sees it when the check runs, so `from time import monotonic
as now` is found as `time.monotonic`. A name is a global, a builtin, a value of the closure, a
name that the function imports itself (relative imports and the names that a package's
`__init__.py` imports included), or a local name, which holds what the code last bound to it in
the order of its lines (`clock = time` then `clock.time()`). A local name of a function, a
comprehension or a class body hides the global of the same name. A call of a
`functools.partial` is a call of the function it wraps. A global that the code binds again
while the flow runs is resolved to the value that the module holds when the check runs.

It knows the type of a value that exists as the check runs, such as a global or what a global
instance holds, of a parameter whose annotation names a class, such as `path: Path` or `report:
InputFile` (in an inner function too), of `self` and `cls` in a method of a class of flow
code, and of a field or a class attribute that a class or its base annotates, such as a field
of a dataclass or a pydantic model. It evaluates each annotation on its own: a string
annotation, such as one under `from __future__ import annotations`, and a name that an `if
TYPE_CHECKING:` block imports both evaluate, and one annotation that does not evaluate leaves
the others known. `Optional[Path]`, `Path | None` and `Annotated[Path, ...]` are a `Path`. It
resolves a method on the type, so a method of a subclass of `Path` that it inherits is a read,
and one of a subclass of `InputFile` is none.

A call that it resolves to one of the calls above is an error. A read through contraagent's
own types is none: an `InputFile` reads the content its hash pins. The check cannot tell the
type of these values: a value that the code computes, such as the result of `Path(name)` or an
item of a list; an attribute that no class annotates, such as one that `__init__` sets; a
parameter whose annotation names two classes or more, such as `Path | InputFile`, or does not
evaluate; and `self` in a method of a class defined inside a function. A call of one of the
methods of `pathlib.Path` above on such a value is taken by the method's name alone:
`report.read_text()` is such a read, whatever `report` is. It is a warning, which says that it
was matched by name; a parameter annotated with one class is resolved instead. The check does
not look at, and reports nothing for:

- a Python task's own function, and a task's `outside_state`, which run as part of a task:
  an inner function decorated with `@python_task`, and a lambda given as `outside_state=`,
  are left out too;
- code of contraagent, of the standard library and of an installed package (under
  `site-packages`);
- a function that the flow takes from a value it computes, such as a callback in a list it
  builds as it runs, or that an object keeps, such as a decorator class that holds the
  function it wraps without `functools.wraps`;
- a name that a module gives only through its `__getattr__`, which the check does not run;
- what another library reads for the flow, such as a file that `pandas.read_csv` opens.

A read that decides nothing of the path, such as a time that goes only into a log line, is
allowed by a comment on its line, or on the comment lines right above it: `# contraagent:
allow clock: the time goes only into a log line`. The comment names what it allows, one or
more of `clock`, `file`, `environment`, `randomness`, `sleep` and `thread`, separated by
commas, and gives the reason after the colon. A comment of that form with another name, or
with no reason, allows nothing, and the check says why.

#### Resuming from another run

A resume continues one run id. To run a flow again under a new run id after a change,
and still not pay again for the work that did not change, start the new run from the
earlier one: `contraagent run ... --run-id docs-2 --resume-from docs`, or
`Pipeline.run(flow, run_id="docs-2", resume_from="docs")`. The new run is **resumed
from** run `docs`:

- It skips each task that run finished, by a resume's rule: the key's last journal
  row there is ok, with the same fingerprint, and the output still reads under its
  output schema. Every other task runs; one that the earlier run finished says why in
  `rerun`, as on a resume, and a divergence is logged the same way.
- It starts from a copy of the earlier run's journal, its rows in `resumed_from.jsonl`. A
  resume of the new run, and a run that resumes from it, read those rows before the new run's
  own journal, so each later run skips what the earlier run finished, also a task that the new
  run did not reach. It copies the in-flight marker of each task an attempt of which the earlier
  run's end cut, without its process, so each later run runs that task again until one finishes
  it. [The run directory](compatibility.md#a-run-that-resumes-from-another) lists every record
  a new run takes over.
- It starts from a copy of the earlier run's spend log, `spend.jsonl`, so its
  [run spend cap](routing.md#budgets) counts what the earlier run spent, and what the runs
  that one resumed from spent, with its own launches: one cap covers the chain of runs. The
  cap's value is the new run's own, larger or smaller, and what was spent stays spent.
- It starts from a copy of the earlier run's `out/`, `emitted/`, `notices/`, `pipeline/`,
  `definitions/`, `arrivals.jsonl`, `cancels.jsonl` and `deadlines.jsonl`, so the outputs,
  the files tasks fill in (`output_of`), the rows tasks emitted, the notices sent to them,
  the pipeline's own records, the [arrival order](#choosing-by-arrival-order) of each
  `Arrivals`, the [cancels](#cancelling-a-task) and the time of each
  [deadline](#deadlines) are as a resume of that run would find them. A person's notices stay in force for a task the new run
  runs again; a notice of flow code is handed only in the invocation that sent it. Each task it skips gets the earlier
  run's contract record and call file, their paths into the earlier run directory made
  paths into the new one, and a journal row: stop `skipped`, the earlier row's
  fingerprint, its parts and its `attempt_id`, and `resumed_from`, the earlier run's id. It gets
  them in the invocation that gives flow code its result, the first one or a resume of the new
  run. Such a row is the monitor's record of the work the new run took over: a resume reads the
  copied row in its place. `run.json` names the earlier run (`resumed_from`: `run_id`,
  `run_uid`). The new run has a run uid of its own.
- The flow is given the results of the tasks it skips in the order the earlier run's
  journal recorded them, and a resume of the new run, or a run resumed from it, reads the
  copied rows in that order, so it takes the same path.
- The working directory is not copied: the files tasks changed there (`changes=`)
  are as they are now, as on a resume. Transcripts and launches stay in the earlier run
  directory. The earlier run is only read, with its lock held while the new run copies
  it; nothing in it changes.
- The earlier run may be of any run format this release reads. The new run is of the
  run format this release writes, and the files of the tasks and kinds it copies or
  takes over take that format's names, as [Upgrading](upgrading.md#run-format-2) says.
- A run that does not exist, one whose journal or `run.json` cannot be read, one of a
  run format this release does not read, one whose files of a task cannot be told apart
  by their names, or one that another process drives is refused (`EarlierRunError`),
  before anything is written. So is `--resume-from` with `--resume`, with `--replay`, or naming the run
  id itself.

A replay is not this: it plays a task's recording by its key, also for a task whose
fingerprint changed (its result's reason says so), and it spends nothing. A run
resumed from another launches every task whose fingerprint changed.

#### When a record cannot be read or written

A resume rests on the journal, on `run.json`, on the spend log and, where a pipeline keeps
one, on the cursor. contraagent takes one of them for empty only when the file is absent:

- A journal or a `run.json` that cannot be read (an I/O error, no permission) raises
  `ContraagentError`, and so does a `run.json` that is empty or is not a JSON object.
  When that happens as the run starts, no task runs and the file stays as it is.
  `resume_from` refuses such an earlier run with `EarlierRunError`.
- A spend log (`spend.jsonl`) that cannot be read raises `ContraagentError` as the run
  starts, and so does one to which the resume cannot append the charges of the launches
  that the end of an earlier invocation cut: a later resume would no longer count those
  launches toward the [run spend cap](routing.md#budgets). No task runs, and the next resume
  charges them.
- A journal line that does not read is a warning line of the run's log, with its line
  number. A resume runs again a task whose last row it was.
- A `cursor.json` that is empty or does not parse raises `ValueError` from
  `CursorStore`, and one that cannot be read raises `OSError`.

A line that was cut short as it was written, by a full disk or a killed process, costs
that line only. As a run starts or resumes, it ends the cut last line of each of its logs
before it reads them, and a line cut while it runs is ended by the next append. A line
that holds a whole row but for its newline is read as that row from then on, and the
first bytes of a row are a line that does not read.

A journal row is on disk before the run goes on, and the output of an ok task is on
disk before its row, so a power loss does not leave a row that says ok for an output
that was lost. The marker of a running task is on disk before the task starts.
`run.json` and `cursor.json` are on disk when they are written, and each change of a
task's [emitted rows](#rows-and-questions-a-task-sends) and of its [notices](#notices) is
on disk when it returns: a power loss takes back no row that `emit` numbered, no notice
that was sent and no notice a session was handed. The other records and the files a task
changes in its working directory are left to the operating system to write. A file
system that has no flush gets none.

A journal row that cannot be written does not stop the tasks: the run goes on to its
end, then raises, and a resume runs that task again. A task whose marker cannot be
written does not start, nor does one whose [life](#hops-and-attempts-of-one-life)
cannot begin in its emitted rows log. It ends with stop `launch_failed`, which the queue retries once by default,
and a resume runs it. A launch round whose reservation of the [run spend
cap](routing.md#budgets) cannot be written to the spend log does not launch either: the
first round of a launch ends its attempt with stop `launch_failed`, and a later round ends
the launch on what the rounds before it gave, its reason saying `no later round launches:
the run's spend log could not be written`. A charge that cannot be written is a warning line
and a count in `record_failures`; a resume counts that round at what it reserved, and does
not count it when the round ran with no run spend cap. A record that only the monitor reads never
fails a task or a run. These are the plan, the flow calls, the deferrals, the rests,
the service events, the launches, the transcripts, the contract records and the
definitions, and the removal of a marker as its task ends. Each failed write is a
warning line and a count in `RunReport.summary["record_failures"]`, and so is an emitted
rows log that the run cannot read as it looks for new rows. So is a row of the arrivals log
that cannot be written: the item is given all the same, and a later resume chooses anew from
that place, as [What a resume does with the order](#what-a-resume-does-with-the-order) says. A transcript that
fails ends for that launch, and its coding agent works on to its end.

### Task tables and the run table

Where and how a task runs is not part of its declaration. It is its kind's task table: the
config file's `[tasks.<kind>]`, over the defaults that the declaration gives as `table={...}`.
A task table holds the kind's routes, its budgets and its caps; the docstring of `TaskTable`
lists the keys, and [Routing](routing.md) says what each one does. The config outranks the
declaration key by key, and a task call's credential (`.options(credential=)`) outranks both.
A kind that no task table gives a budget runs on the defaults that
[Agent tasks](#agent-tasks) names.

The settings of the whole run are the config's run table, `[run]`: how many tasks run at
once, the bound of a `while` loop's passes, the run's deadline and the run spend cap among
them ([The run table](routing.md#the-run-table)). A program gives it as
`Pipeline(config={"run": {...}})`, and `contraagent run` reads it from `--config`.

#### Concurrency: how many tasks run at once

Every task of a run runs in a thread of the run's process. An agent task's thread
waits on its coding agent's process, which mostly waits on a remote model; a Python
task's thread calls its function. A task whose dependencies are done starts once
three limits all have room, and the queue then starts the first such task in its
order:

- The run's slots: `max_concurrent` of the run table (`[run]`), 4 by default, is how many
  tasks run at once. Every running task takes a slot, an agent task or a Python task alike.
  Two `rate_limited` ends in a row halve the slots for `throttle_s`.
- Its kind's limit: `max_concurrent` of an agent task kind, in its task table
  (`[tasks.<kind>]`, `agent_task(..., table=)`), is how many tasks of that kind run at
  once. A Python task kind has no such limit: its task table gives its caps of rows and
  notices only.
- Its claims: each name it claims has room under its claim capacity ("Claims",
  above). Claims hold for agent tasks and Python tasks alike.

A task that cannot start does not hold back the tasks after it: while a long
computation waits for room on its claim, an agent task later in the order takes a
free slot.

A long computation in a Python task holds its slot for as long as it computes. With
4 slots and nothing else to stop them, four such tasks keep every agent task
waiting, although the agent tasks need little of this host. Give the computations
a bound of their own with a claim: each of them claims one name, its claim capacity
is how many compute at once, and `max_concurrent` is that number plus the agent
tasks that should run beside them. The agent tasks then always have their slots,
and take the others too while nothing computes.

::code{file="examples/concurrency/flow.py" from="#: Two measurements" to="class Stats("}

::code{file="examples/concurrency/flow.py" from="@python_task" to="summarize = agent_task("}

::code{file="examples/concurrency/flow.py" from="def pipeline("}

The capacity may instead be a share of the host, a table of what one task needs of it
(`{"local": {"cores": 1}}`, a `PerTask`): as many compute at once as the usable cores hold. Choose
`max_concurrent` above the most that capacity gives, so that slots stay for the agent
tasks. To keep the agent tasks themselves at a number (a provider's rate limit), every
agent task kind claims one more name, with that number as its capacity; a kind's
`max_concurrent` bounds one kind only.

A Python task runs in this process, under its interpreter lock: while a function
computes in pure Python, the other threads of the run, the queue's own included, run
only in turns with it. A computation that takes long belongs in a child process
(`subprocess.run`, `concurrent.futures.ProcessPoolExecutor`) or in a library that
releases the lock while it computes; the task's thread then waits, as an agent task's
does. The example's `measure` runs its computation in a child process.

`run.json` records the run's slots (`max_workers`), and the monitor shows them beside
the running tasks; the plan records each task's claims. `Pipeline.check` warns about a
`[tasks.<kind>]` table of a Python task kind that gives `max_concurrent`, or any key but
`max_emitted`, `max_notices` and `max_notice_length`: it would bound nothing. The run table
gives the run's slots and the capacities, in the config file or, from a program, in
`Pipeline(config={"run": {...}})`.

### A pipeline's own records

Flow code and Python tasks keep what the pipeline wants to see of a run in the run
itself, in its `pipeline/` folder: `contraagent.log(name, row)` appends a row (a dict
or a pydantic model) as one line to the **pipeline log** `pipeline/<name>.jsonl`, and
`contraagent.save(name, value)` writes any JSON value whole as the **pipeline
document** `pipeline/<name>.json`, replacing what it held. `name` is a plain name
without a suffix. They write into the current run: in flow code, the run
`Pipeline.run` is running; in a Python task, the run the task belongs to, on whatever
thread the queue runs it. Anywhere else they raise `NoCurrentRun`. A relay ships them
to a hub with the rest of the run, and a panel reads them back wherever the monitor
reads runs ([the monitor](monitor.md)). In a stub run a Python task the stub agent
plays does not run, so it logs nothing (the kinds that `--execute` matches run and
log); flow code runs as in any run.

In the same places, `contraagent.pipeline_table(name)` reads the pipeline's own
settings: the **pipeline table** `[pipeline.<name>]` of the config file the run was
started with (`contraagent run --config`, `Pipeline(config)`), as parsed. It is an
empty table when the file has none, or the run has no config file
([routing](routing.md)). While `contraagent check` (`Pipeline.check`) builds the
flow, flow code reads the table of the config the check is given, the same table a
run reads, so a flow may read its settings in its body. A check writes no run: what
`log` and `save` write while it builds the flow goes into a temporary directory,
which the check removes.

::code{file="examples/panels/records.py" from="@python_task" to="def words("}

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
to its end, as [Call options](#call-options) says.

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
again sends its notices again in the same order, so each has its position again, as [On a
resume](#on-a-resume) says.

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

A finished task's result is final. A resume skips the task whatever notices and answers it was
sent, by flow code or by a person: they are part of its record, in its notices log, and the
fingerprint the resume compares holds what the task was given as it started, not what it was
sent while it ran. Flow code that runs again on the resume reads the task's recorded rows and
questions, in the order the task sent them, before its result, and a task created from each
of them with the same params is skipped in turn, by its fingerprint, as `run_tests` is. A run
that resumes from another copies the other run's `emitted/` and `notices/` with its `out/`, so
it gives the rows and the questions of the tasks it skips there too, and a person's notices
stay in force for a task it runs again.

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
last life, as the next part says. A resume runs a task again whose recorded rows have no end,
as when the run ended before it wrote the end of them: it would not know how many rows to give.
[Cancelling a task](#cancelling-a-task) says what a resume does with a task that flow code
cancelled.

A task that a resume runs again goes on from the rows of its last life (`on_resume="keep"`, the
default), as a fresh attempt does in one invocation, however that life ended: cut by the end of
the run, failed, cancelled or deferred. As the task first starts in the invocation, when its
fingerprint is the one that life began with, its new life begins with a copy of each of that
life's rows, in their order, with their numbers, up to `max_emitted` (a carry). Its session is
told them, and `contraagent.emitted()` gives them, so the task emits only the rows after them,
and the fetcher above fetches only the pages after those. The flow is given the copies again
from the first row, so a task created from each of them with the same params is skipped, and an
`Arrivals` takes each at the place its record names. In `emitted/<key>.jsonl` a copy names the
life it came from (`from`), and the monitor marks it as carried. Questions are not carried: a
session that still needs an answer asks again.

A kind declared `on_resume="start_over"` (`agent_task`, `@python_task`) does not carry. Its task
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
each of the attempt or the life the record names, or are rows a task that runs again
[carried](#a-task-that-starts-again-goes-on-from-its-rows) from the life the record names. It gives the recorded item at each place, and waits for
it while its task is still to give it, whatever order the tasks end in on the resume. A skipped
task gives the rows, the questions and the result the run recorded of it, so each item the flow
code is given while the `Arrivals` follows the record is the item of the same attempt, or of the
same life, as the one it was given before: the flow code reads what it read before and takes the same path, and the tasks it
creates from the items have the same params and are skipped in turn. An outcome comes from the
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
carried from the life the record names, a copy of the recorded row; when it is a row past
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
line of text that says why. The run writes the cancel to its cancels log (`cancels.jsonl`), on
disk, before it stops the task, so the cancel is a fact of the run. A queued task leaves the
queue and never starts. A running agent task has its launch stopped, and a running Python task
runs to its end. Flow code that awaits the task gets the cancel once the task ended:
`TaskFailed` with the stop `cancelled`, whose `result.reason` is the reason. The cancel wins over
the task's own result: an attempt that ended ok as the cancel came is in the journal as it ended,
and its output never reaches flow code. The journal row of an attempt that ended `cancelled`
holds the cancel's reason. Any task can be cancelled so, with or without
`.options(cancel_unawaited=True)`. The monitor shows a cancelled task with its reason.

::code{file="examples/cancel/flow.py" from="async def review_security_first("}

`cancel` returns True when the cancel holds. It returns False and changes nothing when the
task's result came first, and while the run stops (an interrupt, or the end of the run). A
second cancel of a task records nothing, the first reason stays, and it returns True, as a cancel
of a task the run recorded a cancel of does in every invocation. On a resume, a cancel of a task
the resume skips because it finished returns False: its result came from the earlier invocation;
a cancel of a task the resume skips because an earlier invocation cancelled it returns True. A cancel that cannot be
written, as on a full disk, raises `OSError`: nothing is cancelled, and the task goes on.

A cancel holds in every later invocation of the run, unless the flow call that made it had
received a result that a resume redoes, as [What a resume runs again](#what-a-resume-runs-again)
says. A resume does not start again a task whose cancel holds: it gives flow code the rows the
task emitted before its cancel, in their order, through `async for` or an `Arrivals`, as it
gives those of a task it skips, and then the same cancel, with the recorded reason. So an
`Arrivals` follows its record across the cancel. A run that resumes from another copies its
cancels log, and keeps its cancels too.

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
rows: no cap applies to them, and they need no carry. A run that resumes from another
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
  other content is not a [divergence](#the-flow).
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
task reads it from with `outside_state=` (above): its fingerprint then changes when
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
