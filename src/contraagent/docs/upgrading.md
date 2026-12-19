# Upgrading from 0.14 to 0.15

This topic lists what a pipeline written for contraagent 0.14 changes, or must know, to
run on 0.15. It is the one topic that names the forms of an earlier release. The other
topics state only the forms of this release, and `CHANGELOG.md` lists every change of
0.15.0, also those that need nothing from a pipeline.

Most flows of 0.14 run on 0.15 with no change to their code. The run format is now 2,
so 0.15 does not resume a run that 0.14 started, and continues it as a new run that
resumes from it. A cost is now money: a launch on a
flat-rate login costs 0, and the caps of money refuse some routes they took before and
take some they refused. `agent_task` takes its kind's routing and budgets as one task table,
`table={...}`, and a kind with no budget runs on the default. The numbers of `Pipeline(...)`
are the config's run table, `[run]`, and the classes of the operator are in
`contraagent.config`. A worker's `kill_grace_s` is
10.5 seconds at least, a plugin
with hooks for omp, pi or opencode is rendered again, and a client of the monitor's API
reads version 4.0.0.

## Before you upgrade

Do these steps in this order for a pipeline that runs in production.

1. Finish on 0.14 the runs that you mean to resume under the same run id: 0.15 resumes
   only the runs of [run format 2](#run-format-2), and continues a run of 0.14 as a new
   run id that resumes from it.
2. Read again the costs of the runs on a login, since [a cost is money](#a-cost-is-money),
   declare the billing of each credential that a coding agent can take for the wrong
   kind, and decide each cap of money again for the
   [routes under a cap of money](#routes-under-a-cap-of-money).
3. Give each [worker](#workers) a `kill_grace_s` of 10.5 seconds or more, rename its
   `grace_s` to `timeout_grace_s`, and install 0.15 on each worker's host.
4. Move the routing and budgets of each `agent_task(...)` into its
   [task table](#the-declaration-and-the-task-table), and `partial_on` and
   `keep_failed_changes` of each `[tasks.<kind>]` into the declaration, and give
   [`on_resume="run_again"`](#what-a-resume-does-with-a-task) in place of
   `rerun_on_resume=True`.
5. Move the numbers of each `Pipeline(...)` and the run's keys of `[defaults]` into
   [the run table](#the-run-table), and import the operator's classes from
   `contraagent.config`.
6. Give no `cancel_unawaited=True` to a task call that a flow call returns to its caller
   unawaited: the run now
   [cancels such a task as the flow call returns](#cancelled-and-failed-tasks-in-flow-code).
7. Move each [time box](#time-boxes) into an `async with` block, read `box.expired` after
   it where the code caught the box's `TaskDeferred`, and call the tasks of each finishing
   kind in a shield box.
8. When the runs go to a hub, upgrade the hub first, then the relays, then the clients
   of [the monitor's API](#the-monitor).
9. [Render again](#plugins-render-them-again) each plugin with hooks.
10. [Check the upgrade](#check-the-upgrade).

## Run format 2

A run of 0.15 writes run format 2: a task's files (`streams/`, `emitted/`, `notices/`,
`contracts/`, `calls/`, `definitions/`, `inflight/`, `remote/`) are named one to one
with its key on every operating system. In run format 1, two keys such as `pair:x` and
`pair_x` shared one file. A key of lowercase letters, digits, `-`, `_` and `.` keeps
its name. Any other key is its readable part, then `~` and 8 hexadecimal digits
(`python:fetch-alpha` is `python_fetch-alpha~8ff93308`). A script that opens a task's
file by a name it builds from the key builds it as
[The run directory](compatibility.md#the-run-directory) says.

| 0.14 | 0.15 |
|---|---|
| `--resume` of a run that 0.14 started | `RunFormatError`: resume it on 0.14, or start a new run id that resumes from it |
| `--resume-from` or `resume_from=` a run that 0.14 started | the new run reads it and writes run format 2, as below; `EarlierRunError` when two of its keys shared a file |
| the monitor, an export, a hub and `contraagent notice send` read run format 1 | they read run formats 1 and 2 |
| a recording directory names a task's files as run format 1 | a replay finds each recording by the key it holds, whatever its file is named |

A run that 0.14 started goes on in 0.15 as a new run id that resumes from it:
`contraagent run ... --run-id docs-2 --resume-from docs`, or
`Pipeline.run(flow, run_id="docs-2", resume_from="docs")`, as
[Resuming from another run](tasks.md#resuming-from-another-run) says. The new run skips
each task that the run of 0.14 finished, when its fingerprint is the same, and runs the
others. It only reads the run of 0.14, which stays as it is. It writes run format 2, so
each file of a task that it copies or takes over, the task's notices log, emitted rows
log, contract record and call file, takes the name of run format 2, and so does each
file of a kind in `definitions/`.

A file of run format 1 is mapped to its task by name. The run's `plan.jsonl` and
`journal.jsonl` record the key of each task, and a file whose name is the readable part
of one key alone is that key's. The mapping fails in two cases, and the new run is then
refused with `EarlierRunError`, which names each file and the keys that share it:

- Two keys of the run share one file name in run format 1, such as `pair:x` and
  `pair_x`, or names that differ only in case, which are one file on macOS and Windows.
  The file holds the records of both tasks, and no record tells them apart.
- No key of the run has the file's name.

Such a run is resumed on 0.14 only. Nothing of the new run is written before the
refusal.

## A cost is money

A cost (`cost_usd`) is the money a launch's credential is charged. A launch on a
flat-rate login now costs 0: a `subscription` credential, Claude Code's `oauth_token`,
and `ambient` when the coding agent finds a login rather than a key (Claude Code's
/login, Codex's ChatGPT login, the logins that opencode, pi and omp store, agy's Google
login), and an OpenCode key on a model of `opencode-go`. A metered credential (an API
key, a gateway, Bedrock, Vertex, `ambient` that finds a key) costs what its coding
agent reports, as before.

The coding agent tells which kind a credential is from what it finds on the host. A
credential's table can say it instead, and what it says wins: `billing = "metered"` or
`billing = "flat-rate"` in `[credentials.<name>]`. Declare a key that a coding agent can take
for a login as metered, or it costs 0 and no cap of money bounds it. For the host's own
setup, give a table of `type = "ambient"` and name it as the kind's credential. A pool
takes no `billing`, for each member says its own. Each hop and launch row records its
`billing` and where it came from, and the monitor shows the cost of a launch on a flat-rate
login as flat rate, not as $0.

| 0.14 | 0.15 |
|---|---|
| on a login, `cost_usd` was the list price that Claude Code, omp and pi report | `cost_usd` is 0, and that amount is the list-price estimate, `list_price_usd`, which the monitor shows beside the cost, never as spend |
| a `max_budget_usd` stopped a launch on a login at its list price, and a `max_spend_usd` ended the task | a launch on a login runs under no cost cap; the quota caps (`max_five_hour_pct`, `max_seven_day_pct`) bound how much of a subscription a run uses |
| a round on a metered credential that reported no cost counted as 0 | its cost is not known: a spend cap charges it the cost cap it ran under, `cost_unknown` counts it, and `cost_usd` is then a lower bound |
| a launch under a cost cap went on while a subagent's spend was not known | it ends `budget` the moment its coding agent shows spend whose cost is not known |

A report or a dashboard that added up `cost_usd` of the runs on a login now reads 0
for them: read `list_price_usd` for the estimate. The [budgets](routing.md#budgets) of
the routing topic have the details.

## Routes under a cap of money

A kind with a `max_spend_usd` or a `max_budget_usd` is now refused before anything
launches on a hop of a metered credential whose cost the cap cannot count, and
`contraagent check` reports it:

- a hop that reports a cost of 0 for every call: on a key or a gateway, opencode's free
  models and a model of a gateway whose provider opencode does not know;
- a hop of Claude Code whose model is not one of Claude's.

Codex and agy on their logins are now taken under every cap, since such a launch costs
0. On 0.14 a kind with a `max_spend_usd` was refused there. Give a refused kind a
route that reports its cost, or remove its caps of money and bound it by
`max_turns` and `timeout_s`.

## Workers

A `[workers.<name>]` table refuses a `kill_grace_s` below 10.5 seconds, and
`contraagent check` reports it. After a lost connection the run waits the lease and
`kill_grace_s`, and a worker takes up to 10 seconds to kill a launch it was asked to
stop. A worker's `grace_s`, how long past a launch's `timeout_s` the run waits for the
worker's end, is now `timeout_grace_s`; a run refuses a table that still names `grace_s`
as it starts. A [worker's host](workers.md#start-a-worker) runs the same version of
contraagent as the run, so install 0.15 there too.

## A launch ends with its processes

A launch now ends only once no process of its process group is alive, on this host
and on a worker. A command that the coding agent left running, such as a server it
started for a test, is stopped as the launch ends (SIGTERM, then SIGKILL after 5
seconds). On Linux a process that left the group is stopped too, also one started in a
session of its own. A task that relied on such a process after its launch starts it
itself. A resume stops the processes that the earlier invocation's agents left before it
starts a task, and fails, naming the process groups, when a kill does not end them.

A helper that later attempts and other tasks use becomes a
[service](tasks.md#a-helper-that-outlives-each-launch-restarted-on-request). The run
starts it in its own process and stops it as the run ends. A task that finds it broken
asks flow code to restart it, and a Python task restarts it with
`contraagent.restart_service(name)`.

## Cancelled and failed tasks in flow code

`Pending.output` now raises `ValueError` for a task that finished and did not succeed,
a cancelled one included, as it does for one whose output does not pass its checks.
Read `.output` only of a task that ended ok, or catch the error.

The run now cancels a task called with `.options(cancel_unawaited=True)` also when the flow
call that created it returns and no flow call waits for the task. On 0.14 only the close of
that flow call cancelled it. So when a flow call returns a task's call unawaited, and its
caller awaits it later, the caller gets the cancel: give such a call no
`cancel_unawaited=True`. A flow call that raises still cancels nothing it created.

The cancel is now recorded in `cancels.jsonl`, with the reason `unawaited`, and a resume
does not run such a task again: it gives flow code the same cancel. On 0.14 a resume ran
it. When the flow call that made the cancel had received a result that a resume redoes,
as when a time box deferred a task, or a task failed, and an `asyncio.TaskGroup` then
closed the flow call that waited for the cancelled one, a resume runs the task again, as
on 0.14. See [What a resume does](tasks.md#what-a-resume-does) and `contraagent docs Pending.cancel`.

A cancelled task is counted on its own. `RunReport.summary` holds the keys of the
cancelled tasks (`cancelled`), and its `ok` never counts one, also when its attempt
ended ok as the cancel came. `contraagent run` prints them apart from the tasks done
(`✓ 3/5 tasks done, 2 cancelled`), and lists each with its reason. `RunReport.ok` stays
true with [cancelled tasks](tasks.md#cancelling-a-task).

## Deferred tasks past the grace window

Past the run's grace window (`deadline_s` and `grace_s` of [the run table](#the-run-table)), flow code that awaits a
deferred task now receives `TaskDeferred`, as it does before the window ends. On 0.14 the
flow call that waited was closed with no exception, and a run whose top flow call was
closed so stayed ok without the flow's value. A flow that catches `TaskDeferred` now does
its clean-up and returns; one that does not catch it ends with a flow error, and the run
is not ok. A top flow call that still waits for something other than a task, such as a
deadline of its own, as the grace window ends is closed with an error, a flow error too.
`FlowDriver(past_grace=)` is gone: no deferral closes a flow call
([the run's deadline](tasks.md#a-deadline-over-part-of-a-flow-time-boxes)).

## Time boxes

A time box is now a block of flow code that `async with` enters, not a flow call of its
own. Its deadline is fixed as the block enters it, holds over the tasks created in the block
and in the flow calls it starts, and is never later than the deadline of the box it is in;
the run's deadline is the outermost box
([time boxes](tasks.md#a-deadline-over-part-of-a-flow-time-boxes)). Move the code the
coroutine ran into the block, and the steps that must run however it went after it. A box
is also a source of an `Arrivals`.

A box now catches the `TaskDeferred` of a task it deferred itself: its block ends there with
no exception, and `box.expired` is true after it. Code that caught that `TaskDeferred` around
the box reads `box.expired` after the block instead; a deferral by another box, by the run's
deadline, for a resting credential or for the run spend cap still raises. The finishing
kinds are gone, the run's and a box's. Clean-up after a box goes after its block, where the
box's deadline does not reach it; clean-up past the run's deadline goes in a shield box,
`async with contraagent.time_box(seconds, shield=True)`, whose tasks launch past the
deadlines outside it until the run's grace window ends
([shield boxes](tasks.md#clean-up-past-the-runs-deadline-shield-boxes)). The queue no longer
orders clean-up first as a deadline nears, since it sees a shield box only once the flow
enters it. A resting credential no longer lets any task launch for a grace window.

| 0.14 | 0.15 |
|---|---|
| `result = await time_box(sub(...), deadline_s=600)` | `async with contraagent.time_box(600) as box: result = await sub(...)` |
| `try: await time_box(...)` and `except TaskDeferred:` for the box's own deferral | `async with contraagent.time_box(seconds) as box: ...`, then `if box.expired:` after the block |
| `time_box(..., finishing_kinds=, grace_s=)`, the kinds that launch past the box's deadline for its grace window | their task calls after the block, or in `async with contraagent.time_box(seconds, shield=True)` |
| `time_box(..., slack_s=)` | none: a box orders its tasks for its deadline from the last quarter of its seconds |
| `TimeBox.grace_s`, `TimeBox.finishing_kinds` | `TimeBox.shield`, and `TimeBox.expired` once it caught a deferral |
| `flow_calls.jsonl` time box `grace_s`, `slack_s`, `finishing_kinds` | `shield`, and `expired` in the box's row written again as it caught a deferral |
| `TimeBox(...)`, built by hand | `contraagent.time_box(seconds)`; `contraagent.time_box()` gives the box the code is in, at the top level the run's |
| `TimeBox.flow_call` | `TimeBox.name`, `<flow call>#<number>`; `TimeBox.deadline`, the instant it passes |
| `DeferralCause.flow_call`, the flow call whose time box deferred a task (`deferred.jsonl` `cause.flow_call`) | `DeferralCause.time_box`, the box's name (`cause.time_box`) |
| `FlowCall.time_box`, the flow call's own box | `FlowCall.time_boxes`, the boxes its code entered |
| `FlowDriver.time_boxes(call)` | none: a task takes the boxes of the block that created it (`Task.time_boxes`) |
| `flow_calls.jsonl` `time_box` on the `start` row, counted from `started_at` | a row of event `time_box` for each box the flow call entered, with its `number` and `deadline` |
| monitor `FlowCallNode.time_box` | `FlowCallNode.time_boxes` |

## One key, one task

A key given in the call options (`.options(key=k)`) now names one task in an invocation.
A second call with `k` in one flow call created the task `k~2` on 0.14; on 0.15 it gives
the task the first call created when it is the same call, and raises `ValueError`, which
names what differs, when it is not. A call from another flow call with `k` raised on 0.14,
and now gives the task too. A flow that calls one key twice for two tasks gives each its
own key. A call with no key is numbered as on 0.14: `<kind>-<unit>~2`. See
[Call options](tasks.md#call-options).

## The monitor

The monitor's API is version 4.0.0. A transcript's line about the coding agent's
session (its start, a retry, a rate-limit status, an error, a hook's feedback) is a
session line.

| 0.14 | 0.15 |
|---|---|
| `NoticeEvent` (`contraagent.monitor.api`, `@contraagent/api`) | `SessionLineEvent` |
| its `type` `notice`, also from `normalize_stream_line` and a function given to `register_normalizer` | `session_line` |
| the `cae-transcript` item `notice` and its part `notice` (`@contraagent/elements`) | `line` |

The Japanese words of three states changed, so that no two states share a word. A
script or a guide that quotes them changes too.

| State | 0.14 | 0.15 |
|---|---|---|
| a task that cannot start (its input is missing, a task it waits for failed) | 未実行 | 実行不可 |
| a task the run did not run (deferred, or queued as the run ended) | 実行されず | 未実行 |
| a service that did not start | 開始できず | 開始失敗 |

## Plugins: render them again

The files that `contraagent plugin render` writes for omp, pi and opencode changed.
`omp/index.ts` and `opencode/index.js` now give a hook script omp's `edit` in every
edit mode and opencode's `apply_patch`, once for each file the edit or the patch names,
as Claude Code's `Write` or `Edit`. `pi/index.ts` changed with them, and its hooks run
as before. The files for Claude Code, Codex and agy did not change.
`contraagent check` and `contraagent plugin lint` report a rendered file that is out
of date. Run `contraagent plugin render plugins/<name>` for each plugin, and commit
what it writes. A run does not refuse a plugin whose files are out of date: omp, pi and
opencode then run its hooks as on 0.14.

The tools `emit` and `ask` and contraagent's own MCP server are given to each launch,
not written into a plugin. Only a [role](plugins.md#roles) that names its tools (`tools:`)
names `mcp__contraagent__emit` or `mcp__contraagent__ask` when its kind emits rows or
asks questions.

## The declaration and the task table

A declaration says what a task does; where it runs and what it may spend are its kind's
task table. `agent_task` no longer takes the keys of a task table as arguments of their
own: it takes them as one mapping, `table={...}` (a `TaskTable`, under the same keys),
whose values the config file's `[tasks.<kind>]` outranks key by key, as before. A type
checker finds an argument that moved, and Python refuses it as the module is imported.

| 0.14 | 0.15 |
|---|---|
| `agent_task(..., agent=, model=, effort=, credential=, worker=, model_failover=, fallbacks=, safety_stop_failover=, disallowed_tools=)` | `agent_task(..., table={"agent": ..., "model": ..., ...})`, or the same keys in `[tasks.<kind>]` |
| `agent_task(..., max_turns=, timeout_s=, max_budget_usd=, max_spend_usd=, stall_s=, context_budget=, context_warn_pct=, max_denials=)` | `table={"max_turns": ..., "timeout_s": ..., ...}`, or `[tasks.<kind>]` |
| `agent_task(..., max_concurrent=, retries=, retry_backoff_base=, max_corrections=, max_continuations=, max_turns_growth=)` | `table={...}`, or `[tasks.<kind>]` |
| a kind with no `max_turns` or no `timeout_s`, in code or in the config, refused before anything launched | it runs on 50 turns and 600 seconds a launch, and `contraagent check` names it with how to give it its own |
| `RoutingPlan.build(budgets_required=)` | removed: every kind has a budget |
| `[tasks.<kind>] partial_on` | `agent_task(..., partial_on=[...])` only, as it changes what the flow receives; a task table refuses the key |
| `[tasks.<kind>] keep_failed_changes` | `agent_task(..., keep_failed_changes=True)` only, as it changes the tree the next attempt starts from; a task table refuses the key |
| a `[tasks.<kind>]` table of a Python task's kind, ignored | its `max_emitted` caps the rows the task emits in one life, and its `max_notices` and `max_notice_length` the notices it is sent; `contraagent check` names its other keys, which bound nothing |

A config file of 0.14 that gives a key of 0.15's under its old name or in its old place is
refused with the new one: `'grace_s' (renamed to timeout_grace_s)`, `'partial_on' (moved to
the declaration, agent_task(partial_on=))`.

## The run table

The settings of the whole run are the config's run table, `[run]`, and no longer arguments
of `Pipeline`: `Pipeline(...)` keeps the Python values that a config file cannot hold. A
program gives the run table in the shape of the file, as a mapping:
`Pipeline({"run": {"max_concurrent": 2, "deadline_s": 3600}})`. To keep a config file and
give some keys from code, add them to its table: `PipelineConfig({**loaded.raw, "run":
{...}}, loaded.path)`. `[defaults]` now holds only the defaults of the task tables, and takes
every key of one. A type checker finds an argument that moved, Python refuses it as the
pipeline is built, and a config that gives a moved key under `[defaults]` is refused with
its new place: `'max_passes' (moved to the run table, [run])`.

| 0.14 | 0.15 |
|---|---|
| `Pipeline(..., max_concurrent=, max_passes=, preflight=, keep_transcripts=)` | `max_concurrent`, `max_passes`, `preflight`, `keep_transcripts` in `[run]`, or `Pipeline({"run": {...}})` |
| `Pipeline(..., deadline_s=, grace_s=, slack_s=, overdue_s=, retry_wait_s=, throttle_s=)` | the same keys in `[run]`; `contraagent run --deadline-s` replaces the file's |
| `Pipeline(..., finishing_kinds=["summary"])`, the kinds that launch past the run's deadline | the summary's task call in `async with contraagent.time_box(seconds, shield=True)`; `[run] grace_s` still bounds it; a config that gives `[run] finishing_kinds` is refused with this |
| `WorkQueue(finishing_kinds=)`, `Run.queue(finishing_kinds=)` | none: a task of a shield box (`TimeBox.shield`) launches past the deadlines outside it |
| `CredentialRests(finishing_kinds=, grace_s=, clock=)`, `Run.credential_rests(finishing_kinds=, grace_s=)`, a finishing kind launching on a resting credential for `grace_s` | none: no task launches on a resting credential |
| `CredentialRests.rests(name, kind, account, agent, model)`, `.reason(...)`, `.resting_members(pool, kind, ...)` | the same with no `kind` |
| `Pipeline(..., service_cooloff_s=)` | `[run] service_cooloff_s` |
| `Pipeline(..., claim_capacity={"index": PerTask(memory_mb=1500)})` | `[run.claim_capacity]`, a `PerTask` as a table: `index = { memory_mb = 1500 }` |
| `[defaults] max_passes`, `[defaults] preflight`, `[defaults.claim_capacity]` | `[run] max_passes`, `[run] preflight`, `[run.claim_capacity]` |
| `[defaults]` refused a budget (`max_turns`, `timeout_s`, ...) | `[defaults]` takes every key of a task table, the default of every kind whose table does not give it |
| `Pipeline.max_concurrent`, `.max_passes`, `.preflight`, `.keep_transcripts`, `.queue_options`, `.service_cooloff_s` | `Pipeline.config.run_table()`, each key at its value or its default |
| `PipelineConfig.claim_capacity()` | `PipelineConfig.run_table()["claim_capacity"]` |
| `from contraagent import PipelineConfig, Overrides, Confinement, PerTask, QuotaRule, TaskScope, ResultEnricher, McpServers` | `from contraagent.config import ...`: the classes of the operator; `contraagent` keeps the names a flow's author writes with |

## What a resume does with a task

One argument of the declaration, `on_resume`, says what a resume does with the tasks of a
kind: `"keep"`, the default, as 0.14 did; `"start_over"`, which starts a task that the run's
end cut over instead of going on from the rows it emitted; or `"run_again"`, as
`rerun_on_resume=True` did. A type checker finds the old argument, and Python refuses it as
the module is imported.

| 0.14 | 0.15 |
|---|---|
| `agent_task(..., rerun_on_resume=True)`, `@python_task(rerun_on_resume=True)` | `on_resume="run_again"` |
| `AgentTask.rerun_on_resume`, `PythonTask.rerun_on_resume`, `Task.rerun_on_resume`, a boolean | `on_resume`: `"keep"`, `"start_over"` or `"run_again"` |
| journal `rerun`: `its kind is declared rerun_on_resume` | `its kind is declared on_resume=run_again` |

## Renamed names

Each of these names had a second meaning in 0.14, and 0.15 gives each meaning a name of
its own. Rename them in a flow's code, in its program and in its config. A type checker
finds a renamed argument, and a run refuses a renamed key of the config (`ConfigError`)
as it starts.

| 0.14 | 0.15 |
|---|---|
| `Pipeline(log=)` and `Pipeline.log`, the function given each progress line | `Pipeline(progress=)` and `Pipeline.progress`; `contraagent.log(name, row)` keeps its name |
| `contraagent.engine.Run(log=)` | `Run(progress=)` |
| `.options(cancellable=True)` | `.options(cancel_unawaited=True)`: the run cancels the task once no flow call waits for it; any task can be cancelled with `pending.cancel(reason)` |
| `Task.cancellable` | `Task.cancel_unawaited` |
| `[workers.<name>] grace_s` and `WorkerSpec.grace_s`, how long past a launch's `timeout_s` the run waits for the worker's end | `timeout_grace_s`; the run's `grace_s`, its grace window after its deadline, keeps its name |

## New in 0.15, and optional

These need nothing from a pipeline of 0.14.

- A running task emits rows and asks flow code questions, which flow code reads in the
  order sent (`async for item in pending`) and answers (`ask.answer`). Flow code sends
  the task notices, reads what became of each (`await sent`), and
  [cancels it with a reason](tasks.md#cancelling-a-task). `max_emitted`, `max_notices`
  and `max_notice_length` cap them in each life of the task:
  [Rows, questions, notices and answers](tasks.md#rows-questions-notices-and-answers).
- `contraagent.arrivals(...)` reads the rows, the questions and the results of several
  tasks, the outcomes of notices and deadlines in the order they arrive, and a resume
  gives the same order.
- `max_run_spend_usd` in [the run table](#the-run-table) caps what every
  launch of a run costs together, across its resumes and the runs it resumes from: the
  [run spend cap](routing.md#budgets).
- A kind can declare a [confinement](workers.md#confine-a-kind): what its coding agent
  may read, write and connect to on a worker, and the paths of the worker's host that it
  sees read-only under its working directory (`mount`). A worker's `offer` lists the
  paths of its host that a kind may name. Its paths may name `{unit}`, `{key}` and `{kind}`,
  and its `hide` leaves paths of the host out of what `read` shows. Claude Code, Codex and omp run
  confined, and a kind sees its coding agent's add-ons on the worker with `add_ons = true`.
- `deadline_from` in the run table fixes every deadline of a run, the run's and that of
  each time box, on each invocation (`"invocation"`, the default and the behavior of
  0.14), on the run's first invocation (`"run"`), so they hold across its resumes, or on
  the first invocation of its chain of runs (`"chain"`), which a run that resumes from
  another takes from that run. `run.json` keeps the starts they count from
  (`first_started_at`, `chain_started_at`). Past the deadline the tasks of a shield box
  launch until a grace window after the later of the deadline and the start of the invocation,
  and flow code reads the run's box as an item of an `Arrivals` (`contraagent.time_box()`).
  `contraagent run --deadline-s` and `--deadline-from` give them too.

## Check the upgrade

These steps launch no coding agent and spend nothing.

1. Run [`contraagent check`](testing.md#check-nothing-launches)
   `<file.py>:<flow> --config pipeline.toml --kwargs '{...}'` until it prints ✓. It
   reports a route that a cap of money refuses, a `kill_grace_s` below 10.5 and a
   plugin whose rendered files are out of date. On the line of each kind under a cap of
   money, it shows each credential as metered or flat-rate, and whether a table declared it.
2. Run the tests of the flow on `contraagent.testing.StubAgent`, and correct a test
   that reads `.output` of a failed or cancelled task, or a cost on a login.
3. Type check a client of the monitor's API, which finds `NoticeEvent`.
