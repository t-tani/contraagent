# Compatibility

What a contraagent release keeps from the release before it, and what it may
change. The version is `MAJOR.MINOR.PATCH` ([SemVer](https://semver.org)).

## What is public

- **The public modules' names**: each name in the `__all__` of `contraagent`,
  `contraagent.config`, `contraagent.backends`, `contraagent.engine`,
  `contraagent.plugins`, `contraagent.monitor`, `contraagent.monitor.api` and
  `contraagent.testing`, with its signature, its fields and its documented
  behaviour. Each object has one public path, and a class's or a function's
  `__module__` names it (a type alias, such as `PanelBody`, has none of its own).
- **The types they reach**: every contraagent type that a public signature, a
  field or an argument given to a callback names is exported from a public module:
  a class; a protocol, the type of a function a user writes (a quota rule, a scope, a
  validator, a panel, a callback), whose docstring states the call; or an alias, a
  union of exported types. An alias of literal values is not a type of its own: the
  annotation lists its values (`Task.executor: Literal["agent", "python"]`).
- **The command line**: the commands and their options, as `contraagent --help`
  and `contraagent <command> --help` print them, and the exit status each `--help`
  states at its end.
- **The pipeline config file**: its tables and keys, as
  `examples/reference/pipeline.toml` writes every one of them and the JSON Schema
  `schemas/pipeline.schema.json` states them. A first line
  `#:schema <path to pipeline.schema.json>` in a config file gives the schema to an
  editor that reads the directive (Taplo, Even Better TOML).
- **The files a run writes**: the layout of `runs/<run>/` and the records in it, of
  the run format its `run.json` names, as [the run directory](#the-run-directory)
  lists them.
- **The monitor's HTTP API**: the endpoints and responses of the OpenAPI document
  `contraagent monitor --openapi PATH` writes, versioned by its `api_version`
  (`/api/info`): its major part goes up when a field is removed, renamed or changes
  meaning, its minor part when one is added.
- **The run steps**: what `contraagent.testing.RunSteps` notes of a run, each `RunStep`
  as its JSON (`RunStep.model_dump_json`, a line of the file `RunSteps(path=)` writes): its
  fields, the values of `step`, and which steps a run makes, in which order, as the module
  docstring of `contraagent.testing` says.
- **The hub's protocol**: what relays send a hub, the OpenAPI document
  `contraagent hub --openapi PATH` writes. A hub is upgraded before its relays
  ([Operating a hub](hub-operations.md)).
- **The Lean specification**: the names of the Lake package in the repository's `lean/`
  folder that [the Lean specification](#the-lean-specification) lists, with the statement of
  each theorem and the definition of each assumption.

`contraagent docs --path` prints where these documents are; `schemas/` holds the
JSON Schemas, and the documentation site serves them under `/schemas/`.

## What is not public

- `contraagent._internal`, and any name that starts with `_`.
- The wording of a message: an exception's text, a log line, a warning, a `repr`.
  The exception's class is public.
- A transcript's lines (`streams/<file>.stream.jsonl`): they are what the coding
  agent printed, in its own format.
- The files of a run directory that [the run directory](#the-run-directory) marks
  as not public.
- The page the monitor serves. The npm packages `@contraagent/api`,
  `@contraagent/ui` and `@contraagent/elements` have versions and documentation of
  their own.

## Changes that break nothing

- A new public name, module, command or option.
- A new optional parameter with a default, or a new keyword-only parameter with
  a default.
- A new field of a record, of a response, or of a type a callback is given. A
  reader of a record or a response ignores a field it does not know; a journal row
  keeps the row extras a pipeline adds.
- A new value of a journal row's `stop` or of a deferral's `cause`.
- A new run step (`RunStep.step`), or a new field of a run step. A reader of run steps
  passes over a step it does not know.
- A new table or key in the config file.

## Versions

| Release | May break the public API | Says so in |
|---|---|---|
| `0.x.0` (a minor release before 1.0) | yes | `CHANGELOG.md`: each break under Changed or Removed, a renamed name as old → new |
| `0.x.y` (a patch release before 1.0) | no | |
| `x.0.0` from 1.0 (a major release) | yes | `CHANGELOG.md`, and the deprecation warnings of the releases before it |
| `x.y.0`, `x.y.z` from 1.0 | no | |

## Deprecation

From 1.0, a public name, parameter, option or config key that a major release
removes or renames first warns for at least two minor releases: using it warns
with `ContraagentDeprecationWarning`, which names what replaces it. Before 1.0, a minor release renames or removes without a warning, and
`CHANGELOG.md` names the replacement.

## The run directory

`runs/<run>/` holds one run. A file that is public keeps its path and its form within
a run format; one marked "run format only" keeps its path, and its content is read
through the monitor's API, which is public.

| Path | What it is | Public |
|---|---|---|
| `run.json` | the run: who drives it, its arguments, its format, its preflight, quota caps and run spend cap | yes: `run.schema.json` |
| `journal.jsonl` | one row per finished attempt | yes: `journal.schema.json` |
| `resumed_from.jsonl` | of a run that resumes from another (`resume_from`), the rows of that run's journal as it read them, which a resume of this run and a run that resumes from it read before `journal.jsonl` | yes: `journal.schema.json` |
| `launches.jsonl` | one row per launch of a coding agent | yes: `launches.schema.json` |
| `plan.jsonl` | every task the flow created | yes: `plan.schema.json` |
| `flow_calls.jsonl` | each flow call's start, the time boxes its code entered, and its end | yes: `flow_calls.schema.json` |
| `deferred.jsonl` | each deferred task and its cause | yes: `deferred.schema.json` |
| `rests.jsonl` | each start and end of a credential's quota rest | yes: `rests.schema.json` |
| `services.jsonl` | each start and stop of a service | yes: `services.schema.json` |
| `spend.jsonl` | what each launch round reserved of the run spend cap before it launched, and what it cost, over every invocation of the run and every run it resumes from | yes: `spend.schema.json` |
| `arrivals.jsonl` | the order in which each `Arrivals` of the flow code gave its items, which a resume follows | yes: `arrivals.schema.json` |
| `workers.jsonl` | each worker's hello, once per connection: its host and its [canary](workers.md#check-a-worker) | yes: `workers.schema.json` |
| `cancels.jsonl` | each task the run cancelled, with the reason and the cause: every later invocation keeps a cancel of cause `flow`, and runs again a task whose cancel is of cause `redone`, one that a flow call made after it received a result that a resume redoes | yes: `cancels.schema.json` |
| `deadlines.jsonl` | the deadline of each time box flow code entered, which a box entered again on a resume takes when `deadline_from` is `"run"` or `"chain"` | yes: `deadlines.schema.json` |
| `cursor.json` | a resume cursor (`CursorStore`), when a pipeline keeps one | yes: `cursor.schema.json` |
| `emitted/<key>.jsonl` | the rows a task emitted while it ran and the questions it asked, by life | yes: `emitted.schema.json` |
| `checkpoints/<key>.jsonl` | the values of a Python task's checkpoints (`contraagent.checkpoint`), each with its name and the task's fingerprint | yes: `checkpoints.schema.json` |
| `notices/<key>.jsonl` | the notices sent to a task, the answers to its questions among them, each handing of them to a session, and the refused notices and answers of flow code | yes: `notices.schema.json` |
| `calls/<key>.json` | the call file an agent task's launch was given | yes: the model `contraagent.backends.CallFile` |
| `out/` | the tasks' outputs, at the paths their kinds' `output_name` gives | yes: each one's schema is its task's output; for rows, each line's is the row's model |
| `out/<...>.message.txt` | the whole final message beside an output taken out of it (`unwrap`) | yes: plain text |
| `pipeline/<name>.jsonl`, `pipeline/<name>.json` | the pipeline's own log and document (`contraagent.log`, `contraagent.save`) | yes: the rows and the values the pipeline wrote |
| `contracts/<key>.json`, `definitions/<kind>.json` | what each task and each kind declared | run format only |
| `inflight/<key>.json` | a marker per task that is running | run format only |
| `remote/<key>.json` | the processes a worker last reported of a task's running launch, on the worker's host ([Workers](workers.md)) | run format only |
| `streams/<file>.stream.jsonl` | each agent task's transcript | the path only: the lines are the coding agent's |
| `trends.json` | the monitor's digest of a finished run, made again from the logs whenever they change | no |

In a path, `<key>` is the task's file name, which the run format gives. In run format 2 it is
one for each key on every operating system. A key of lowercase letters, digits, `-`, `_` and
`.`, of at most 96 characters, that is a file name on every system is its own file name: the
rows of `review-api` are in `emitted/review-api.jsonl`. Any other key is its readable part,
every character but a letter, a digit, `-`, `_` and `.` made `_`, then `~` and 8 hexadecimal
digits of a hash of the key: the rows of `python:fetch_pages-api` are in
`emitted/python_fetch_pages-api~d385beeb.jsonl`. In run format 1 it is the readable part
alone, `emitted/python_fetch_pages-api.jsonl`, which two keys can share. Read a task's key from
the records, such as `plan.jsonl`, not from a file name.

Beside the run directory, `runs/<run>.lock` is the run lock, and a relay keeps its
place in `<runs-dir>.relay.json` ([the hub](hub.md)); neither is public. A
recording directory (`--record DIR`) is laid out as [testing](testing.md) shows.
What contraagent writes outside these is listed in
[Coding agents](agents.md#directories-outside-the-run).

### A run that resumes from another

A run that resumes from another (`Pipeline.run(resume_from=)`, `contraagent run
--resume-from`) is a new run id. It takes over these records of the earlier run, so that a
resume of it, and a run that resumes from it in turn, find each one as a resume of the earlier
run would. A chain of runs, each resumed from the one before, so carries each record to its
last run.

| Record | What the new run takes over |
|---|---|
| the journal (`journal.jsonl`) | copied: the rows a resume of the earlier run reads, that run's own `resumed_from.jsonl` first, into `resumed_from.jsonl`, which every later run reads before the new run's `journal.jsonl`. A task the new run skips also gets a row in `journal.jsonl` (`resumed_from`) as flow code is given its result, the monitor's record, which a resume passes over for the copied row |
| the in-flight markers (`inflight/`) | copied, without the process: the marker of each task an attempt of which the earlier run's end cut, so a later run runs it again until one finishes it |
| the emitted rows (`emitted/`) | copied, the cut last line of each log ended |
| the checkpoints (`checkpoints/`) | copied, the cut last line of each log ended |
| the notices (`notices/`) | copied, the cut last line of each log ended and its current life closed |
| the arrivals (`arrivals.jsonl`) | copied, the cut last line ended |
| the cancels (`cancels.jsonl`) | copied, the cut last line ended |
| the deadlines of the time boxes (`deadlines.jsonl`) | copied, the cut last line ended, when `deadline_from = "chain"`; else not copied, and the new run fixes its own |
| the first start of the chain of runs (`run.json` `chain_started_at`) | copied: a deadline counted from it (`deadline_from = "chain"`) holds across the chain; the new run's own first start (`first_started_at`) is its own |
| the outputs (`out/`), `pipeline/`, `definitions/` | copied |
| `contracts/<key>.json`, `calls/<key>.json` | copied for each task the new run skips, as flow code is given its result |
| the spend (`spend.jsonl`) | copied, the cut last line ended, and each reservation that the earlier run's end left with no charge charged at its amount, as a resume charges it: the new run's run spend cap counts what every run of the chain spent, under the new run's own `max_run_spend_usd` |
| `launches.jsonl`, `streams/`, `plan.jsonl`, `flow_calls.jsonl`, `deferred.jsonl`, `rests.jsonl`, `services.jsonl`, `workers.jsonl`, `remote/`, `cursor.json` | not taken over: they stay in the earlier run directory |

The working directory is not copied: the new run works in it as it is, as a resume does. The
promise `taken_over` of [the Lean specification](#the-lean-specification) states the same, and
proves that each promise that speaks of a resume holds on every chain of resumes and runs that
resume from another.

## Run formats and schemas

`run.json` names the run format of its run directory: `format`, a whole number.
This release writes run format 2 and reads run formats 1 and 2. A `run.json` without
`format` is of run format 1.

| File | JSON Schema (in `schemas/`) |
|---|---|
| `run.json` | `run.schema.json` |
| `journal.jsonl` | `journal.schema.json` (one line) |
| `resumed_from.jsonl` | `journal.schema.json` (one line) |
| `launches.jsonl` | `launches.schema.json` (one line) |
| `plan.jsonl` | `plan.schema.json` (one line) |
| `flow_calls.jsonl` | `flow_calls.schema.json` (one line) |
| `deferred.jsonl` | `deferred.schema.json` (one line) |
| `rests.jsonl` | `rests.schema.json` (one line) |
| `services.jsonl` | `services.schema.json` (one line) |
| `spend.jsonl` | `spend.schema.json` (one line) |
| `arrivals.jsonl` | `arrivals.schema.json` (one line) |
| `workers.jsonl` | `workers.schema.json` (one line) |
| `cancels.jsonl` | `cancels.schema.json` (one line) |
| `deadlines.jsonl` | `deadlines.schema.json` (one line) |
| `cursor.json` | `cursor.schema.json` |
| `emitted/<key>.jsonl` | `emitted.schema.json` (one line) |
| `notices/<key>.jsonl` | `notices.schema.json` (one line) |
| `checkpoints/<key>.jsonl` | `checkpoints.schema.json` (one line) |
| the config file (`pipeline.toml`) | `pipeline.schema.json` |

- **What changes the run format**: a record or a field removed or renamed, a field
  whose type or meaning changes, another layout. A new field or a new record does
  not.
- **Resume**: `Run` (and so `Pipeline.run(..., resume=True)` and
  `contraagent run --resume`) resumes a run directory of the run format the release
  writes, and refuses one of any other run format with `RunFormatError`, leaving the
  directory as it is. Resume it with the release that wrote it, or start a new run id
  that resumes from it: a resume from another run (`resume_from`) reads a run of every
  run format the release reads, writes the format the release writes, and refuses with
  `EarlierRunError` a run whose files it cannot map to their tasks, as
  [Upgrading](upgrading.md#run-format-2) says.
- **Reading**: the monitor, an export, a relay and a hub read run directories of
  every run format the release reads. From 1.0, a release reads every run format
  that the releases of its major version wrote. A release that writes a new run
  format, or stops reading one, says so in `CHANGELOG.md`.

## The Lean specification

The repository's `lean/` folder is a Lake package, `contraagent`. It states in Lean 4 what a
run of `Pipeline.run_async` promises flow code, and proves it. Another Lake project can
require it and prove its own theorems from those promises. Such a theorem then rests on
contraagent's proofs, and a release that changes a promise it uses fails its build.

Require the package at the tag of the release that the pipeline runs on. The tag is the
version that `contraagent --version` prints, and the package is in the `lean` folder of the
repository:

::code{file="examples/lean/lakefile.toml"}

In a `lakefile.lean`, the same line is
`require contraagent from git "https://github.com/t-tani/contraagent" @ "0.15.0" / "lean"`.
The project's `lean-toolchain` names the Lean that `lean/lean-toolchain` names at that tag:
Lake builds a dependency with the project's own Lean, and the proofs are checked with that
Lean only. A theorem of the project imports one module, `Contraagent`, and takes a run up to
some point as flow code observed it (`ObservedRun`), and the assumptions that the promises it uses
name. It speaks of the run through the run steps flow code observed (`ObservedRun.steps`, each a
`RunStep`, the steps that `contraagent.testing.RunSteps` notes, under the same names) and the
predicates of `ObservedRun`, such as what flow code gets of a task, the start and the finish of an
attempt, the cancels the run holds and a later point of the same run (`ObservedRun.Later`), so it
names no part of the state of the description, which a release may change:

::code{file="examples/lean/Downstream.lean"}

The repository's `lean/Contraagent/Pipeline/Pipeline/Promises.lean` states each promise and
each assumption, and its `lean/README.md` says each one in words ("What flow code may rely
on"). A resume begins an invocation of the same run, or the first invocation of a run that
resumes from it (`PipelineState.resume` with `taken`), so each promise holds on a chain of
runs of any length, each of which resumes from the one before (`taken_over`,
`taken_result_final`). The first build clones the repository, about 60 MB, and compiles the
131 modules of the package's library that `Contraagent` imports, of its 182: about a minute
and a half on 12 cores, and about 150 MB of build files, which later builds reuse.

These are the package's public names. The first is the module to import, and each other is
a declaration by its full name:

```text
Contraagent
Contraagent.PipelineConfig
Contraagent.PipelineEnv
Contraagent.OnResume
Contraagent.PipelineState
Contraagent.PipelineState.initial
Contraagent.PipelineState.Reachable
Contraagent.PipelineState.Invocations
Contraagent.PipelineState.resume
Contraagent.PipelineState.driver
Contraagent.PipelineState.noticesOf
Contraagent.PipelineState.emittedOf
Contraagent.PipelineState.cancelOf
Contraagent.PipelineState.spendOf
Contraagent.PipelineState.arrivals
Contraagent.PipelineState.lastRows
Contraagent.PipelineState.outcomeOf
Contraagent.PipelineState.knownOutcome
Contraagent.recordOf
Contraagent.FlowDriverState.resultsOf
Contraagent.FlowDriverState.rowsGiven
Contraagent.IdsApart
Contraagent.LocalGroupStops
Contraagent.MeteredTrue
Contraagent.ReportsTrue
Contraagent.Spends
Contraagent.FlowDecides
Contraagent.InLaunchGroups
Contraagent.PipelineState.WaitsOver
Contraagent.HostPlay.LeaseFacts
Contraagent.KernelEnforces
Contraagent.KernelEnforcesActs
Contraagent.MeasuredAsSeen
Contraagent.NoOutsideActs
Contraagent.EgressResolves
Contraagent.BwrapMounts
Contraagent.WorkerAsInstalled
Contraagent.PipelineState.Promises.result_final
Contraagent.PipelineState.Promises.taken_over
Contraagent.PipelineState.Promises.taken_result_final
Contraagent.PipelineState.Promises.resent_unhanded
Contraagent.PipelineState.Promises.notice_once
Contraagent.PipelineState.Promises.notice_outcome_true
Contraagent.PipelineState.Promises.notice_outcome_final
Contraagent.PipelineState.Promises.notice_decided_at_end
Contraagent.PipelineState.Promises.python_reading_ends
Contraagent.PipelineState.Promises.notice_failed_decided
Contraagent.PipelineState.Promises.notice_outcomes_resumed
Contraagent.PipelineState.Promises.notice_resent
Contraagent.PipelineState.Promises.cancel_recorded_first
Contraagent.PipelineState.Promises.cancel_wins
Contraagent.PipelineState.Promises.cancel_stopped
Contraagent.PipelineState.Promises.cancel_final
Contraagent.PipelineState.Promises.stopped_no_cancel
Contraagent.PipelineState.Promises.arrivals_recorded
Contraagent.PipelineState.Promises.resume_takes_record
Contraagent.PipelineState.Promises.resume_same_attempt
Contraagent.PipelineState.Promises.resume_takes_refused
Contraagent.PipelineState.Promises.rows_on_disk
Contraagent.PipelineState.Promises.rows_numbered
Contraagent.PipelineState.Promises.keep_goes_on
Contraagent.PipelineState.Promises.not_keep_starts_over
Contraagent.PipelineState.Promises.run_again_not_skipped
Contraagent.PipelineState.Promises.rows_carried
Contraagent.PipelineState.Promises.carried_reread
Contraagent.PipelineState.Promises.reader_in_order
Contraagent.PipelineState.Promises.one_life
Contraagent.PipelineState.Promises.spend_recorded
Contraagent.PipelineState.Promises.launch_cost
Contraagent.PipelineState.Promises.run_spend_bounded
Contraagent.PipelineState.Promises.reportsTrue_charged
Contraagent.PipelineState.Promises.flat_rate_charged
Contraagent.PipelineState.Promises.money_caps_refuse
Contraagent.PipelineState.Promises.runner_stops
Contraagent.PipelineState.Promises.one_live_attempt
Contraagent.PipelineState.Promises.resume_waits_lost
Contraagent.PipelineState.Promises.confined_within
Contraagent.PipelineState.Promises.confined_apart_worker
Contraagent.PipelineState.Promises.unconfined_refused
Contraagent.PipelineState.Promises.answer_one_question
Contraagent.PipelineState.Promises.no_wait_left
Contraagent.PipelineState.Promises.shield_launch
Contraagent.PipelineState.Promises.box_catches_own
Contraagent.PipelineState.Promises.deadline_counts_from
Contraagent.RunStep
Contraagent.ObservedRun
Contraagent.ObservedRun.reached
Contraagent.ObservedRun.invocations
Contraagent.ObservedRun.of_reachable
Contraagent.ObservedRun.Later
Contraagent.ObservedRun.Within
Contraagent.ObservedRun.Later.apart
Contraagent.ObservedRun.Later.prefix
Contraagent.ObservedRun.current
Contraagent.ObservedRun.Apart
Contraagent.ObservedRun.delivered
Contraagent.ObservedRun.gets
Contraagent.ObservedRun.started
Contraagent.ObservedRun.ended
Contraagent.ObservedRun.skipped
Contraagent.ObservedRun.runningKeys
Contraagent.ObservedRun.running
Contraagent.ObservedRun.cancelReason
Contraagent.ObservedRun.cancelled
Contraagent.ObservedRun.cancelledAtStart
Contraagent.ObservedRun.crashed
Contraagent.ObservedRun.resumed
Contraagent.ObservedRun.follows
Contraagent.ObservedRun.starts
Contraagent.RunStep.runStart
Contraagent.ObservedRun.delivered_gets
Contraagent.ObservedRun.result_final
Contraagent.ObservedRun.one_live_attempt
Contraagent.ObservedRun.cancel_wins
Contraagent.ObservedRun.cancel_stopped
Contraagent.ObservedRun.cancel_final
Contraagent.ObservedRun.cancel_kept
Contraagent.ObservedRun.cancel_lifted
Contraagent.ObservedRun.result_once
Contraagent.ObservedRun.checkpoint_from_record
Contraagent.ObservedRun.checkpoint_raised
Contraagent.ObservedRun.box_deadline_step
Contraagent.ObservedRun.deadline_counts_from
Contraagent.ObservedRun.started_logged
Contraagent.ObservedRun.called_before_started
Contraagent.ObservedRun.key_one_task
Contraagent.ObservedRun.finished_before_give
Contraagent.PipelineState.ObservedStep
Contraagent.PipelineState.ObservedFrom
Contraagent.PipelineState.Observed
Contraagent.PipelineState.Reachable.observed
```

A theorem's statement and an assumption's definition name other definitions of the package,
and those are public with them: a change of one is a change of the statement. Only a release that
[may break the public API](#versions) removes or renames a public name or changes a statement,
and `CHANGELOG.md` says so. A patch release changes none of them, and any release may add a
name or a promise.
