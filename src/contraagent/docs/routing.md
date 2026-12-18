# Routing and credentials

The code declares what a task is. The TOML file decides where it runs: coding agent,
model, effort, credential, failover chain, and budgets. A declaration may give its kind's
defaults as one task table, `agent_task(..., table={...})` (a `TaskTable`, under the keys of
`[tasks.<kind>]`), which the file outranks key by key. The demo's, whose agent `stub` is the demo's
own `Backend` that `examples/demo/run.py` registers (`contraagent check ... --stub`
checks a config that names it):

::code{file="examples/demo/pipeline.toml"}

## Precedence

Highest first: overrides (`Pipeline(overrides=...)`, e.g. from command-line
flags), the kind's `[tasks.<kind>]` table, the declaration's `table=`, `[defaults]`, the
built-in default. A credential has one more place, the task call (below): it sits
under the overrides and over the kind's table.

`[defaults]` takes every key of a task table. Each is the default of every kind whose task
table, in the file or in its declaration, does not give the key: where the kind runs (`agent`,
`model`, `effort`, `credential`, `model_failover`, the worker, [Workers](workers.md)), its
budgets (`max_turns`, `timeout_s`, `max_spend_usd`, `max_corrections`, ...), its caps
(`max_concurrent`, `max_notices`, `max_notice_length`, ...) and its `confinement`, under
each kind's own, key by key. `[[defaults.fallbacks]]` is the failover chain of every kind
without its own. A `context_warn_pct` in `[defaults]` reaches only a kind with a
`context_budget`. A Python task's kind reads only `max_emitted`, `max_notices` and
`max_notice_length` of it.

A key that an earlier release read and this one does not is refused with where it went:
a worker's `grace_s` is `timeout_grace_s`, a task table's `partial_on` and
`keep_failed_changes` are arguments of `agent_task` alone, and the settings of the whole run
that `[defaults]` held (`max_passes`, `preflight`, `claim_capacity`, ...) are keys of
[the run table](#the-run-table).

Refused before anything launches: an effort the coding agent's CLI does not accept, an unknown agent in a chain,
under a [spend cap or a run spend cap](#budgets) a hop on a metered credential whose coding
agent reports no cost or a cost of 0 for every call, under a run spend cap a metered hop of a
kind with no cost cap, and any credential problem (below). A `[tasks.<name>]` table that names no task
of the flow is reported, not fatal: one config file often serves several flows,
but it may be a typo.

A pipeline keeps its own settings in the same file, each in a **pipeline table**
`[pipeline.<name>]`. Flow code and Python tasks read one of the run's config (or of
the config a check is given) with
`contraagent.pipeline_table(name)` ([tasks](tasks.md)), other code with
`PipelineConfig.table(name)`; either is an empty table when the file has none.
contraagent never checks the keys inside; a `pipeline.<name>` that is not a table is
refused. Any other top-level table is refused before
anything launches.

## The run table

The run table, `[run]`, holds the settings of the whole run, not those of a kind. A program
gives them in the same shape, as a mapping, `Pipeline(config={"run": {"max_concurrent": 2}})`.
The command line's `--preflight`, `--deadline-s` and `--deadline-from` replace the file's.
A malformed or unknown key is refused before anything launches, with every other problem of
the config. The docstring of `PipelineConfig.run_table` and [the reference
file](#every-table-and-key) give each key's values and default.

- `max_concurrent` (4): how many tasks run at once, across kinds
  ([Concurrency](tasks.md#concurrency-how-many-tasks-run-at-once)). A kind's own
  `max_concurrent` caps that kind further.
- `max_passes` (10): how many passes a `while` loop of flow code may make
  ([Loops and passes](tasks.md#loops-and-passes)).
- `max_run_spend_usd`: the [run spend cap](#budgets).
- `deadline_s`, `deadline_from`, `grace_s`, `finishing_kinds` and `slack_s`: the run's
  deadline ([time boxes](tasks.md#a-deadline-over-part-of-a-flow-time-boxes)).
- `overdue_s`, `retry_wait_s` and `throttle_s`: how long a task that can start waits before
  it comes first, the wait before a retry, and how long rate limits halve the tasks at once.
- `claim_capacity`: how many tasks hold each claimed name at once, the table
  `[run.claim_capacity]` ([Claims](tasks.md#claims-one-task-at-a-time-on-a-name)).
- `service_cooloff_s`: how long after a service failed to start a task tries it again
  ([Services](tasks.md#services-a-server-that-the-tasks-of-a-claim-share)).
- `preflight`: the [preflight](#preflight) policy.
- `keep_transcripts` (true): whether each launch writes its stream file.

## Budgets

`max_turns` and `timeout_s` have defaults: a kind that no task table gives them runs on
50 turns and 600 seconds a launch. `contraagent check` names each such kind, and how to
give it its own. `timeout_s` is a number of seconds above 0, so every launch ends in a bounded time.

The caps of money (`max_budget_usd`, `max_spend_usd` and `max_run_spend_usd`) count a
launch's cost: the money its credential is charged. A **metered** credential is charged for
each call: an `api_key`, a `gateway`, `bedrock`, `vertex`, and `ambient` when the coding agent
finds a key. A launch on one costs what its coding agent reports. A **flat-rate** login is
charged no money for a call: a `subscription`, Claude Code's `oauth_token`, and `ambient` when
the coding agent finds a login. A launch on one costs 0. It runs under no cost cap, its round
reserves 0 of a run spend cap, and no cap of money refuses its hop; the
[quota caps](#quota-caps) bound how much of the subscription a run uses. Claude Code, omp and
pi still report what such a launch would cost at their list prices. contraagent keeps that
amount as the launch's list-price estimate (`list_price_usd` on the hop, the journal row and
the launch row, summed in `RunReport.summary`), never as its cost, and the monitor shows it
apart from the cost. Each coding agent tells which kind a credential is from what it finds on
the host, as it does at a launch (`Backend.metered`). For `ambient`, Claude Code looks for a
cloud provider, a gateway or an API key in its variables, then a subscription's /login; Codex
reads the mode of its `auth.json`; opencode, pi and omp read the login they store for the
model's provider, which is flat-rate when it is an OAuth login; agy uses its Google login
unless its settings name the Gemini API. A credential it cannot tell is metered. An OpenCode
key bills a model of `opencode-go` to the Go subscription, flat-rate, whose usage windows
contraagent reads as a quota, and a model of OpenCode Zen (`opencode`) as it goes, metered.

A credential's table can say which kind it is: `billing = "metered"` or
`billing = "flat-rate"` in `[credentials.<name>]`. What it says wins over what the coding
agent tells, and without it the coding agent decides, as above. Declare it when the coding
agent can guess wrong: a key that it takes for a login would cost 0, and no cap of money would
bound what the key is charged. To declare it for the host's own setup, give a table of
`type = "ambient"` and name it as the kind's credential. A pool takes no `billing`, for each
member is billed as its own table says.

`contraagent check` shows on the line of each kind how its chain is billed: `billing: metered
(declared)` when every hop is billed alike, else each route and credential with its own,
such as `claude/opus@key metered (declared), claude/opus flat-rate (as claude tells)`. It warns
once for each credential that a coding agent takes for a flat-rate login from what it found on
the host (`ambient`, or a key), and that no table declares, however many kinds use it. Such a
launch records a cost of 0, so the run's costs read 0 whether or not a cap of money is set. The
warning names the table that declares it:

```
  summarize: claude/sonnet effort=medium max_turns=10 timeout_s=300; billing: flat-rate (as claude tells)
  review: claude/sonnet effort=medium max_turns=10 timeout_s=300; billing: flat-rate (as claude tells)
  warning: routing: credential ambient: claude takes it for a flat-rate login on this host, so each launch records a cost of 0; to declare it, add [credentials.host] with type = "ambient" and billing = "flat-rate", and set [defaults] credential = "host" (contraagent docs routing, Budgets)
```

A credential that is charged for each call although its coding agent takes it for a login
declares `billing = "metered"` in its table instead.

Each hop of the journal, each row of `launches.jsonl` and each `charged` row of `spend.jsonl`
records which its launch was, as `billing` (`metered` or `flat-rate`), and where that came
from, as `billing_from` (`declared`, or `agent` when the coding agent told). The monitor shows
the cost of a hop on a flat-rate login as flat rate, not as $0, so a wrong judgement does not
read as a launch that spent nothing.

`max_budget_usd` caps a launch's cost as the coding agent reports it: Claude Code enforces it
itself; on omp, opencode and pi contraagent sums the cost the agent reports for each API
call and ends the launch (`budget`) once it passes the cap. Under the cap, contraagent also
ends a launch (`budget`) the moment the agent shows spend whose cost is not known. Codex and agy
report no cost, so the cap does not hold there on a metered credential. A metered hop that
reports a cost of 0 for every call, or a Claude Code model that is not one of Claude's, is
refused under the cap, which a paragraph below explains. [Coding agents](agents.md) has each agent's
budgets in one table. Every key: the reference at the end.

`max_spend_usd` (in a task table) caps what one task's launches cost
together, every round of every hop of every attempt: the task's spend cap. Each launch
runs with what the task may still spend as its cost cap, when that is less than its own
`max_budget_usd`. Once the task has spent its cap, no later round, hop or attempt of it
launches, and the task ends on the result of its last launch, its reason naming the cap
(`4.1 USD of the task, max_spend_usd 4`). A coding agent, or contraagent for it, reads the
launch's cost after each API call and stops the launch past its cost cap, and contraagent
stops a launch under a cost cap the moment the cost of some of its spend is not known. So a
launch goes past its cost cap, and a task past its spend cap, by at most what one API call
of the launch's own model costs, or what one subagent that the launch waits for costs, whose
cost comes as that subagent ends. Codex and agy
report no cost, so a kind with a `max_spend_usd` is refused before anything launches
when a hop of its chain runs on one of them with a metered credential. A metered hop whose
calls report a cost of 0 for every call, or whose model Claude Code has no price for, is
refused under a `max_spend_usd` or a `max_budget_usd`. A coding agent that reports a cost may still report none for one round: a
round killed or crashed before its agent reported, a model with no price, or a subagent that
runs on in the background or whose spend the agent's output does not show. That round's cost
is [unknown](concepts.md), not 0, the launch ends there when it runs under a cost cap, and the
task's spend cap is charged the cost cap the round ran under. The spend counts the attempts of
one run: a resume that runs the task again starts its spend from nothing.

`max_run_spend_usd` in [the run table](#the-run-table)
caps what every launch of the run costs together, of every task and across every
invocation of the run and every run it resumes from: the run spend cap. A spend cap bounds one task, so the cost of a run
grows with the number of tasks its flow creates; the run spend cap bounds the run, and the
two hold together. It is a number of USD above 0.

The run holds the money in escrow. Before each launch round, the round reserves what it may
spend: the smaller of what its task may still spend and its own `max_budget_usd`. When that
fits in what the run has left, the round reserves it and launches with it as its cost cap.
When it does not fit and other rounds hold reservations, the round waits until one of them
ends, and asks again. When it does not fit and no other round holds a reservation, the
round reserves all that is left and launches under it. After the round, its reservation is
released and the run is charged what the round cost. A round of unknown cost, such as one
whose launch raised an exception after its coding agent may have run, is charged what it
reserved, the most it could cost but for that one call or subagent, and its `charged` row in `spend.jsonl`
says `"unknown": true`. A round whose launch started no process, such as one refused because
the run is stopping, cost nothing and is charged 0. A round that waits has not launched,
so `stall_s` does not count the wait, and a cancel of its task ends the wait. Each launch
can go past its cost cap by that one call or subagent, so the run can go past its cap by that
much for each launch that runs at once. Across the invocations of the run, a launch that the
end of an invocation cut, and a round of unknown cost, are counted at what they reserved
(below), though each may have cost that much more: the run can go past its
cap by that much more for each of them, and no further. The run spend cap counts the
launches of the run's tasks. The [preflight](#preflight) launches before them, one turn on
each route it probes, and its probes are not counted.

Once the run has spent its cap, no round launches, and the queue starts no task: every task
it would start then, a Python task too, is deferred, so that the run ends, with the cause `run_spend` (`the run spent its run spend cap (20.4 USD of the
run, max_run_spend_usd 20)`). An attempt that launched before ends on the result of its
last launch, and no fresh attempt follows. Its reason names the run spend cap where the cap
kept a launch back: `no later hop launches: 20.4 USD of the run, max_run_spend_usd 20` for
the next hop of the failover chain, `no later round launches: ...` for a correction or a
continuation round, after the errors of the checks that the correction would have sent back,
and `no fresh attempt follows: ...` for a fresh attempt. The spend cap of a task is named in
the same way. An attempt that launched nothing is deferred. A round whose reservation cannot
be written to the spend log does not launch: [a record that cannot be
written](tasks.md#when-a-record-cannot-be-read-or-written) says what follows.

A deferred task runs on a resume. A resume counts what the earlier invocations of the run
spent, from the run's spend log (`spend.jsonl`), so give the resume a larger
`max_run_spend_usd`, or none, to let the deferred tasks run. A launch that the end of an
invocation cut (a kill, a lost host) never reported its cost, so the resume counts it at what
it reserved; a resume that cannot write these charges to the spend log raises
`ContraagentError` before any task runs. An invocation with no run spend cap reserves nothing,
so a launch that the end of such an invocation cut is not counted: a later resume with a cap
counts only the rounds that ended. In the same way, a run directory whose earlier invocations
wrote no spend log, of a release with no run spend cap, counts from 0. A run resumed from
another (`--resume-from`) is a new run that starts from a copy of that run's spend log: its cap
counts what every run of the chain spent, and so does a run resumed from it in turn. Its cap is
its own, `max_run_spend_usd` of the new run: a larger one lets the deferred tasks run, and
what was spent stays spent. `RunReport.summary` holds what the run spent (`run_spent_usd`), the
runs it resumes from included, and its cap (`max_run_spend_usd`), and the monitor shows both on
the run's page, with what of it the rounds whose cost was not known were counted at.

A run spend cap needs a cost cap on every kind that runs on a metered credential, and a cost
on every metered launch. A metered hop of a kind with neither `max_spend_usd` nor
`max_budget_usd` is refused before anything launches, and `contraagent check` reports it: each
round on it would reserve all that the run has left, so the run's launches would run one at a
time. Codex and agy report no cost, so under a run spend cap a metered hop on one of them is
refused for every kind, and so is a metered hop that reports a cost of 0 for every call. A
hop on a flat-rate login is refused for none of these: its rounds cost 0 and reserve 0. They
still launch only while the run has something left of its cap, as any round does. Each session's first prompt says
what the session may spend, when its launch has a cost cap.

On a metered credential a cost cap counts the cost that the coding agent reports, so a hop
that reports a cost of 0 for every call is refused before anything launches for a kind with a
`max_spend_usd` or a `max_budget_usd`, and for every kind under a run spend cap: the
credential is charged for each call, so a cost of 0 for the tokens a call used is not what it
cost. Each of its calls has an unknown cost, so a launch under a cost cap would end at its
first call. contraagent does not price the tokens itself: that would count money that was
never paid, or miss money that was. On a flat-rate login the same hop costs 0, and no cap
refuses it. So is a hop of Claude Code whose
model is not one of Claude's, `model` itself or the one an alias points to
(`ANTHROPIC_DEFAULT_SONNET_MODEL`, ...): Claude Code's price table may not know it, and Claude
Code says so only as the launch ends. `contraagent check` reports the refusal
(`the task caps its spend (max_spend_usd 4), and opencode reports a cost of 0 for each call of
openai/gpt-5.6-luna as credential ambient: ...`). opencode reports what each call cost at the
prices of its model catalogue (`opencode models --verbose`), which contraagent reads as a
launch with the hop's credential reads it. With a ChatGPT login of the `openai` provider, the
catalogue prices every OpenAI model at 0; the login is flat-rate, so the hop costs 0 and runs
under any cap of money, with the `ambient` credential and with a `subscription` credential of
that login. With an OpenAI key (`api_key`) it prices them at their list prices, and the hop
is accepted. The catalogue also prices opencode's free models at 0, and a model of a gateway
whose provider opencode does not know: on a key or a gateway, such a hop is refused under a
cap. pi with the same ChatGPT login, Claude Code on a subscription and omp on a login report
the models' list prices, which are the launch's list-price estimate.

A model of Claude's that is newer than the price table of the Claude Code CLI that runs it is
not refused before it launches: its name is one of Claude's, and Claude Code says that it has
no price for the model only as the launch ends. Until then, Claude Code holds the launch to its
cost cap at a price it estimates, so the launch may spend more than its cost cap when that
price is lower than the real one. The round's cost is then unknown, and a spend cap is charged
as for any round of unknown cost.

`max_emitted` (in a task table) caps the rows a task of a kind that emits rows may emit,
its hops and attempts in one invocation of the run together. `max_asks` (in a task table)
caps the questions a task of a kind that asks questions may ask in one life, counted as
`max_emitted` counts rows. `max_notices` and `max_notice_length` (in a task table or
`[defaults]`) cap the notices flow code sends one task: how many one life of the task holds,
a person's with flow code's, and how many characters one has. A Python task's kind has a
task table too, and it reads these three keys of it, `max_emitted`, `max_notices` and
`max_notice_length`; `contraagent check` names any other key it gives, which bounds nothing.
[Rows a task emits](tasks.md#rows-a-task-emits-while-it-runs),
[the cap of questions](tasks.md#the-cap-and-the-records) and
[Notices from flow code](tasks.md#notices-from-flow-code) say what a refusal does.

`max_turns` caps a launch's turns. A turn is one response of the launch's model,
one API call, with every tool call that the response asks for, whether the tool
calls run in parallel or one after another. A call that a subagent makes is not a
turn of the launch. Every coding agent counts turns in this way. Claude Code and
opencode stop before the turn past the cap. On omp and pi, contraagent stops the
launch when that turn begins; on Codex, when that turn ends, because Codex does not
report the start of a turn; on agy, when that turn's text begins, or when the turn
ends if it has no text. `LaunchResult.num_turns` is the count, and the reason
of a launch that stopped on `max_turns` gives it with the cap.

A launch that stopped on `max_turns` moves its task to the next hop of the failover
chain, which starts a session of its own with the whole budget. Once the chain is
spent, the task gets no fresh attempt by default, because the same budget would stop
the same work in the same place. A kind whose tasks must finish can give them more
turns in two ways, in a task table:

- `max_continuations` (0 to 10, default 0) resumes the session of a launch that
  stopped on `max_turns`, with the whole budget again, before the task moves to the
  next hop. Each such round is a continuation round. The agent keeps what it has
  done and read, so this suits work that only needs more turns. A continuation is
  no correction: it does not count against `max_corrections`. On Codex a tool call
  of the turn past the cap may have run before the launch stops, so the agent may
  run it again in the continuation round.
- `max_turns_growth` (1 to 10, default 1) multiplies `max_turns` for each fresh
  attempt: the n-th fresh attempt has `max_turns * max_turns_growth ** n` turns,
  rounded up, within the kind's `retries`. Each attempt starts a fresh session, so
  this suits work that went wrong in a way that a new start can avoid.

The journal row records the continuation rounds (`continuations`) among its
`rounds`, and each hop the `max_turns` it ran under.

`context_budget` caps a launch's peak context: the whole input (fresh input,
cache read and cache write) of its largest API call. Claude Code, opencode and agy
launches end `context_budget` once one call passes it; omp, pi and Codex report
each call's tokens but are not stopped. `context_warn_pct` (1 to 99, in a task
table or `[defaults]`) is a percent of `context_budget` and
stops nothing: an attempt whose peak context passed it is recorded
(`context_warned` in the journal, beside `context_budget` and
`usage.peak_context`) and logged (`[context] <key>: peak context ...`). The
journal's `usage.context_window` is the window of the model the peak context was
on, as the coding agent reports it: in its stream (Claude Code, Codex, omp RPC) or,
when the stream gives none, in its model catalogue for the model the launch ran on
(omp `-p`, pi, opencode; `Backend.context_window`). `launches.jsonl` holds it and
`context_pct`, the peak context as a percent of it, both null when the coding agent
reports no window. A kind with
a `context_warn_pct` but no `context_budget` is refused before anything launches;
`[defaults].context_warn_pct` applies to every kind with a `context_budget` and
none of its own.

`max_corrections` (0 to 20, default 3, in a task table) caps the corrections of a kind: how many times in all an output that
fails its checks goes back to the same session, by the stop hook within a round or by a
resume ([contracts](contracts.md#checked-twice-by-the-same-rules)).
A value out of that range is refused before anything launches.

`max_concurrent` (in a task table) is how many tasks of a kind
run at once. The run's own limits sit beside it, and
[Concurrency](tasks.md#concurrency-how-many-tasks-run-at-once) says how they work
together: the run's slots, a kind's limit and the claims, and how a claim keeps long
Python tasks from taking the agent tasks' slots.

`disallowed_tools` (in a task table) lists tools a kind's
launches may not use, in Claude Code's names: a whole tool (`WebFetch`) or a
tool with a pattern of what it is given (`Bash(rm:*)`). It narrows what the
role's `tools:` allow. Claude Code denies both (`--disallowedTools`); opencode
whole tools and a pattern of a command (`Bash(git push:*)`), a path (`Read(secrets/**)`,
`Edit(...)`), a domain (`WebFetch(domain:example.com)`) or a skill (`Skill(deploy)`),
each after the rule the tool had, so the rest of the tool stays allowed; a pattern of
another tool there is refused; omp, in an extension of contraagent's own that sees
each call before it runs, whole tools and a pattern of a command, a path read or
written (`Read`, `Write`, `Edit`, `MultiEdit`; an `Edit` pattern also denies omp's
`ast_edit` whole), a domain or a skill, so a pattern of another tool there is refused; pi whole tools (`--exclude-tools`), so a pattern there is refused;
agy, by a deny rule of its permissions, a command or its prefix (`Bash`,
`Bash(git push:*)`), a file or a directory read or written (`Read(secrets/**)`,
`Write`, `Edit`, `MultiEdit`, `NotebookEdit`), a domain or an MCP tool
(`mcp__<server>__<tool>`), so another tool, or a wildcard inside a pattern, is refused
there;
Codex has no way to deny a tool. A route that cannot deny what the task names is
refused before anything launches (`Backend.tool_deny_problem`), failover hops
included ([Coding agents](agents.md)).

## Failover

Each kind gets its own failover breaker: on a 429 the task walks its chain of
(agent, model, credential) hops, and a half-open probe returns to the primary
once the provider's stated cool-off has passed. Until then every task of that
kind starts on the hop, not only the one that was rate limited (the log says so:
`[route] <key>: starting on hop 2/2 ...`).

Any other failure of a launch (an error, a refusal, a timeout, an output still
off-contract after its correction rounds, ...) moves only that task to the next hop; the
next task still starts on the primary. Two failures do not move it: an input
that is off-contract (nothing was launched) and a launch that ran as another
identity than its credential (`credential_mismatch`). A launch ended by a signal does
not either. Once the run's stop began (on SIGTERM or SIGINT), no task moves to a later hop
and no fresh attempt follows: the attempt ends on its last launch.

A failover hop can name the stops it is for (`stops`): the stops of an earlier hop's
launch after which a task may take it. A hop without `stops` is for every stop. A task
whose launch ended on another stop passes the hop over and takes the next hop that is
for its stop, so a mirror of the same model for quota does not get a task that the model
refused. A 429 opens the breaker only onto a hop for `rate_limited`. When no hop after
the launch is for its stop, the launch's own stop stands. The stops a hop can name are
every stop but `completed`, `invalid_input` and `credential_mismatch`; the `[route]` line
of a kind shows them (`hop 2/3 omp/... on rate_limited, api_error`). Claude Code's own
model failover (`model_failover`) never takes a hop that names its stops.

An output still off-contract once its corrections are spent ends the launch
`invalid_output`, which moves the task to the next hop and is retried as any other
failure, so each hop and each fresh attempt spends `max_corrections` again. Both
are on by default, because whether an agent writes its output can depend on the
model: another hop may write it. A hop whose `stops` leave out `invalid_output` is not
taken for it, and the kind's `retries` bounds the fresh attempts (`retries = 0`: none).

A launch refused for its credential (`auth_failed`: a 401 or 403, such as an expired or
revoked key, or a model the key may not use) is refused the same way on every later
launch. So the credential **rests** on that launch's coding agent and model for the rest
of the run: later tasks pass the hop over without a launch, the rest in their journal row
(`skipped_hops`, `stop: "auth_failed"`), and a pool goes on to its next member at once.
Another model of the same credential still launches. A task with every hop refused
fails `auth_failed` without a launch; it is not deferred, since nothing in the run changes
the credential. When the last hop a task reached was refused after a hop that ran, the
attempt ends on the stop of the hop that ran (`timeout`, for example), with the refused hop
in its `hops`. `rests.jsonl` records the rest as it begins, and the monitor shows the
identity paused on that model. A resumed run starts with no such rest.

A launch that ended well can still have had a safety stop: a safety classifier
stopped part of it, and it went on (`SafetyStop`, the journal's `safety_stops`). It
may then have finished without the work, saying that it could not do it, in an
output that passes its checks. A kind's `safety_stop_failover` names the parts whose
safety stop moves such a launch to the next hop, which starts the task again:
`"response"`, a response of the launch's own model, and `"tool"`, a request of a
model that a tool calls (Claude Code's `WebFetch` summarizes a page on a smaller
model of its own). A hop on another model of the same coding agent keeps that
tool, so a `"tool"` safety stop needs a hop on another coding agent. The last hop's
result stands. An output that a safety stop left off-contract fails its checks and
fails over as any failure does, with no `safety_stop_failover`.

::code{file="examples/reference/pipeline.toml" from="[tasks.research]" to="# A base kind's table"}

An override of the agent or the model (`contraagent run --agent omp`) runs every
kind there and nowhere else: no kind has failover hops. An override of the
credential (`Overrides(credential=...)`) is every hop's credential as well.

## Preflight

The preflight probes every distinct route of the run's reachable kinds once,
before the first task: a model its coding agent does not list is dropped
without a launch, and every other route gets one minimal launch (`max_turns=1`).
The probes run at the same time. Each probe has the longest `timeout_s` of the
kinds whose chain holds its route: a route that cannot answer one word in that
time cannot finish any of their tasks. A route whose probe does not complete
(a 429, an error, no answer in that time) is dropped.
Past the first 8 routes the rest are kept unprobed. Each failover chain is rebuilt on the routes left. The preflight policy says what
happens to a kind with no route left:

| Policy | A kind with no route left |
|---|---|
| `substitute` | runs on the first route that answered, when that route runs as the kind's own credential; else it runs as configured |
| `stop` | the run raises `PreflightStopped`, naming each such kind and why each of its routes was dropped; nothing launches |
| `off` | nothing is probed (the default) |

`preflight = "stop"` in [the run table](#the-run-table), or `contraagent run --preflight
stop`, which replaces the file's. `run.json` records what the preflight did (`preflight`: the policy, the
routes dropped and the kinds that held them, each kind moved from one route to
another, each kind left as configured and why, and the kinds that stopped the
run), and the monitor returns it with the run's plan (`Plan.preflight`).

## Credentials

Three questions, answered in three places:

| Question | Answered by |
|---|---|
| What may this task's data be sent under? | the task, in code: the traits it `requires` (e.g. `zdr`) |
| Which identities exist, and what are they? | the config: `[credentials.<name>]`, each with a type and its `traits` |
| Which identity does each task use? | the config: `credential` in `[defaults]`, `[tasks.<kind>]` and each failover hop; for one task, its call |

With no credential configured, every task runs as `ambient`: the host's own
setup, untouched. `ambient` carries no traits, so a task that requires any never
runs on it. Traits are free-form labels; what they promise (zero data
retention, company billing) is for whoever writes the config to know. Secrets
are references (`env:NAME`, `file:/path`) read in the launching process and
never written anywhere.

Each coding agent says which credential types it can use:

| type | claude | omp | opencode | pi | codex | agy |
|---|---|---|---|---|---|---|
| `subscription` | the `/login` in a `CLAUDE_CONFIG_DIR` | the login in an omp profile; a ChatGPT login (`provider = "openai"`) runs `openai-codex/<model>`; an OpenCode one is `OPENCODE_API_KEY`, which omp also reads from its `.env` files | the provider's stored login (`opencode providers login`) | the `/login` in a pi agent directory (`config_dir`, by default `~/.pi/agent`); for `opencode` and `opencode-go` with no such login there, opencode's stored login | the ChatGPT login in a `CODEX_HOME` (`provider = "openai"`) | the Google login agy keeps in the system's keyring (`provider = "google"`; it names no `config_dir`) |
| `api_key` | Anthropic | any provider (`<PROVIDER>_API_KEY`) | any provider | any provider (`<PROVIDER>_API_KEY`) | OpenAI (`CODEX_API_KEY`) | a Gemini API key (`provider = "google"`: `GEMINI_API_KEY`) |
| `oauth_token` | `CLAUDE_CODE_OAUTH_TOKEN` | Anthropic | — | Anthropic | — | — |
| `gateway` | an Anthropic-API endpoint (bearer or API key, custom headers) | a provider endpoint (`litellm` by default) | a provider endpoint: a provider opencode knows (`anthropic`, `openai`, ...) keeps its own API, another name is OpenAI-compatible | an OpenAI-compatible endpoint (`litellm` by default, custom headers) | a Responses-API endpoint (bearer or API key, custom headers) | — |
| `workload_identity`, `bedrock`, `vertex` | yes | — | — | — | — | — |
| `pool` | several of the above used as one (`in_order`, `round_robin`) | the same | the same | the same | the same | the same |

A **gateway** is your own endpoint: LiteLLM, a company proxy, a self-hosted
API. Claude Code speaks the Anthropic Messages API to it; omp, opencode and pi
address it as a provider, so its models are `<provider>/<model>`
(`litellm/<model>`; on opencode, `anthropic/<model>` with `provider =
"anthropic"` and a `base_url` ending in `/v1`). pi speaks the OpenAI
chat-completions API to `base_url`, and its token stays in the environment, not
in the `models.json` that names the provider. Codex speaks the OpenAI Responses
API to it (`<base_url>/responses`, so `base_url` ends in `/v1`), as a model
provider named after `provider`; its models are the gateway's own names.

A **pool** uses several credentials as one. `in_order` uses the first member
until it answers 429, then the next; `round_robin` turns to the next member on
every launch. A member that answers 429 rests on that model for the provider's
stated retry-after, one refused for its credential rests on that model for the rest of
the run, and the task goes to the next member at once; with every
member resting, the route's own failover takes over. A pool carries only the
traits every member carries.

## A task call's credential

A kind runs as one credential, but the data of one unit may have to go under another
account. The task's call options name it, as the name of a `[credentials.<name>]`
(`.options(credential="company")`):

::code{file="examples/credentials/flow.py" from="#: The documents"}

::code{file="examples/credentials/pipeline.toml"}

The rule is that the narrower choice outranks the wider one, and an override
outranks them all. The config outranks the declaration because a declaration is the
default of a whole kind. The config has no table for one unit, so the task call is
the only place that can name a credential for it, and it outranks the kind's
`[tasks.<kind>]` table, the declaration's `table=` and `[defaults]`. An override
(`Overrides(credential=...)`) is the choice of the person who runs the pipeline and
outranks the call too: the task runs as the override's credential, and the log says so.

The call's credential is the credential of every route of the kind: the primary and
each failover hop, whatever credential the hop names. A 429 or a refusal moves the task
to the next hop as the same credential, never to another identity. Two hops that become
the same route are one hop. The tasks of one kind and one call credential share a
failover breaker of their own: a 429 as that credential does not move the kind's other
tasks, and a 429 of theirs does not move these.

A credential that does not exist, that does not carry a trait the task `requires`, or
that the coding agent of one of the routes cannot use with its model, is refused before
the task launches: by `contraagent check` for the tasks the flow creates before its
first wait, by `Pipeline.run` before anything launches for those same tasks, and at the
task call for a task an async flow creates later (a `ValueError` in that flow call).
The preflight does not probe a route as a call's credential.

A call's credential that rests on its quota is passed over like any resting
credential: every hop is on it, so the task is deferred, not failed.

The `[route]` line of a kind names the kind's credential. `contraagent check` adds the
tasks whose call options name another one to their kind's line (`credential=company for
summarize-beta, by their task calls`), and a run's `[start]` line names the call's
credential (`[start] summarize-beta credential=company`). With an override, neither
does, since the override's credential is in effect.

A credential is who the work is billed to, not what the work is: it is not part of the
fingerprint, and a resumed run that names another credential for a call skips the task
it already finished. `plan.jsonl` records the call's credential (`credential`) when it is
in effect, and the journal records the credential each launch ran as, as for every task.

## Quota caps

A subscription's quota (its 5-hour and weekly usage) belongs to the account,
so its caps are the credential's: `max_five_hour_pct` and `max_seven_day_pct`
in its `[credentials.<name>]` table (on a pool, the cap of each member that
sets none). `Pipeline(quota_rule=fn)` adds a test of your own: `fn(credential,
reading)` returns why the credential rests now, or None, from its latest reading
(`QuotaReading`); or the reason and when the rest ends, `(reason, datetime)` (a time
with no zone is UTC).

A credential past a cap or the rule **rests** until the window its reading
names resets. Nothing launches as it meanwhile: a pool passes over the member,
and a task skips the hop without launching it and takes the next hop of its
failover chain (a gateway, an API key), the reason in its journal row
(`personal rests: 5-hour usage 93%, max 90%; ran on hop 2/2 ...`) and the hop
it passed over in `skipped_hops`. A task with no hop left is deferred at once:
it spent nothing and did not fail (`RunReport.deferred`, not `failed`), a task
that reads its output is deferred with it, and `deferred.jsonl` says why, as does the
monitor ("not run" and the cause). A task of `finishing_kinds` still launches
on a resting credential for `grace_s` after the rest began, as it does past a
deadline.

A rest by the rule lasts until the end the rule gave with its reason, and the rule
is not asked again before it: a daily budget rests to the next day's start, a weekly
one to the weekly window's reset. A rule that gives a reason alone rests the
credential while the reading it judged stands: until the earliest reset among that
reading's windows (a window that names no reset stands for its length after the
reading arrived). Nothing launches on a resting credential, so no
newer reading comes; after that time the stale reading no longer counts, the
credential does not rest, and the next launch brings a reading for the rule to
judge again. The rest records the reading it judged (`reading`: when it arrived,
each window's usage and reset) and its end (`until`).

`run.json` records the run's caps (`quota_caps`) and the rule's name
(`quota_rule`), and `rests.jsonl` each rest as it begins and ends: the window,
the reading, the cap (or what the rule said and the reading it judged) and when it
ends. The
monitor's overview shows them beside each account's usage: the limit on each
window, the identity paused until when, and its rests over the run.

The readings are those the coding agents report: Claude Code when a session
starts or resumes, omp at each launch, Codex with each API call of a ChatGPT
login. opencode and pi report none, so for an `opencode-go` model contraagent reads
the OpenCode Go subscription's usage itself at each launch, from the endpoint OpenCode's
console serves (`<base>/v1/usage` with the key; omp reads the same): the 5-hour and
weekly windows, and the monthly one by name in `windows`. agy reports none in its
stream either, so for a Google login contraagent reads the plan's usage before a
launch (`agy -p /usage --output-format json`, which calls no model; one report serves
the launches of a minute): the weekly and 5-hour windows of the group of models the
launch's model is in. The run starts
from the newest of recent runs' journals and takes each launch's as it ends, so
tasks that start together all start before the first of them reports the cap is
reached. A credential with no readings (a gateway, an API key, an OpenCode Zen model)
never rests on a quota. A quota opencode is refused on ends the launch
`rate_limited` at once: opencode itself would wait as long as the provider asks.

A reading names the **account** that reported it, so one credential's accounts
are kept apart: `ambient` is each coding agent's own login (two accounts when
Claude Code and omp are logged in as different users), and a credential's token
can be replaced between runs. A hop is judged by the readings of the account a
launch on it bills (`Backend.account`): an earlier token's 98% does not rest the
new one. The account is a digest (SHA-256 over a fixed prefix,
the source and the value, cut to 12 hex digits), never the value: Claude Code's
is its login's `oauthAccount.accountUuid` (in the config directory's
`.claude.json`; for an ambient launch, a key or token in its environment first)
or the token or key the credential holds; omp's is the account its usage report
names. An OpenCode key is its own account on every agent: the digest of the key
opencode, pi or omp would send (on omp, `OPENCODE_API_KEY` of the launch's
environment, else of omp's `.env` files, the launch's working directory's first), so one login used on all three is one
account, and a rest on one of them holds on the others. A UUID and a token of one account give two digests, so a reading counts
for the source it came from. A reading with no account (an older journal) counts
for every account of its credential.

A reading keeps what the coding agent reported beside the two windows: every
window by its name (`windows`, a model's own such as `seven_day_opus` too), the
window the status is about (`status_window`), the threshold past which it warns
(`threshold_pct`), whether usage past the limit is allowed (`overage_status`,
`overage_disabled_reason`, `using_overage`), and any other field as `extra`.

What is guaranteed:

- **Before launch**, every route of every kind (failover hops and pool members
  included) is checked: the credential exists, carries the traits the task
  requires, and the coding agent can use it with that model. A 429 can never
  move a ZDR task onto a subscription.
- **Nothing else in the environment.** For any credential but `ambient`, every
  credential-selecting variable, and every variable that looks like a secret
  (`*_API_KEY`, `*_AUTH_TOKEN`, ...), is removed from the child before the chosen
  one is set. A tool that needs a key of its own gets it back through
  `Pipeline(env=...)`.
- **Nothing the agent loads by itself.** Claude Code runs with empty config
  directories, so a key that does not work fails instead of falling back to a
  stored login. omp runs in a profile with no stored logins; omp keeps some
  logins outside its profiles, so for providers other than `anthropic`,
  `openai-codex` and `litellm` a task that requires traits is refused on omp.
  omp also reads `.env` files at start (the launch's working directory's, its agent
  directory's, its config root's and `~/.env`), and fills from them every
  variable the launch's environment leaves unset: when one of them sets the key
  or endpoint variable of the launch's provider and the credential does not, the
  binding says which file, and a task that requires traits is refused on omp. opencode gets no
  stored login but the chosen one, and the chosen key in its launch config,
  over any key in the user's own opencode config; an OAuth login (which opencode
  refreshes and writes back over every stored login) is not narrowed, so a task
  that requires traits is refused on it. Codex runs with an empty `CODEX_HOME`
  and without the user's `config.toml`. agy keeps its Google login in the system's
  keyring and uses a Gemini API key only when its `modelProvider` setting is
  `gemini`: a launch sets that setting for itself, to `gemini` for an `api_key` and
  to agy's own for a `subscription`, so a key that does not work fails instead of
  falling back to the login.
- **What the agent says it used.** A launch whose reported credential source
  does not match its credential ends `credential_mismatch` and is not ok.

The journal records each launch's credential *name*, never a secret.

## Every table and key

The JSON Schema of the file is `schemas/pipeline.schema.json` beside this page
([Compatibility](compatibility.md)); the reference file's first line gives it to an
editor that reads `#:schema`.

::code{file="examples/reference/pipeline.toml"}
