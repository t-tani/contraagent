"""Coding agents for tests: a stub agent, a `Backend` that plays scripted replies instead of an
LLM, and a process agent, which runs as a coding agent's process does; and what notes the steps of
a run that flow code observes (`RunSteps`).

Only the coding agent is replaced. The runner, the output checks and the
correction rounds, failover, retries, the journal and the monitor all run as
they do in production, so a flow's wiring is tested without spending tokens:

    stub = StubAgent({
        "summarize": lambda launch: {"unit": launch.unit, "points": ["a", "b", "c"]},
        "review": [fails(), {"approved": True, "note": "ok"}],   # one reply per launch
        "summarize-beta": rate_limited(),                          # a task key outranks its kind
    })
    report = Pipeline("pipeline.toml", backends=stub.backends()).run(docs, units=["alpha", "beta"])
    assert [l.key for l in stub.launches if l.resumed] == []

A reply is one of:

* a value: the output to write (a pydantic model or a dict as JSON, a `str` as is), or for
  a task whose output is its final message (`output_from="message"`), the final message;
* `writes(value)`: the same, explicitly (a JSON list output needs it); `writes(value,
  quota=QuotaReading(five_hour_pct=80))` also reports a quota reading, as a coding
  agent does, so quota caps and `quota_rule` rest the credential in a test; `writes(rows,
  stop=Stop.TIMEOUT)` (`Stop` from `contraagent.backends`) writes and then ends the
  launch on `stop`, as a launch the runner
  stopped after it wrote what it had (`agent_task(partial_on=)`); rows (`Rows[Row]`) are
  a list, written one JSON object per line;
* `writes_example()`: the output's example: at every part of its JSON Schema, the first
  of its `examples` (a model's own, a field's), else the smallest value that part
  accepts; a text output's from `Annotated[str, Field(examples=[...])]`, else `stub`;
  rows are one row. A
  schema rule it cannot build where there is no example (`pattern`) fails the launch and
  names the rule. As a task's only reply (not in a list, not from a callable), a value its
  validators reject ends the task `invalid_output` after one round: no correction round
  and no retry, which would write the same value;
* `writes_nothing()`: the launch completes and leaves no file;
* `fails(stop, reason)`: the launch ends on `stop` (default `error`);
* for a task whose kind emits rows (`agent_task(emits=)`), `writes(value, emits=[row,
  ...])`, `writes_nothing(emits=...)` or `fails(..., emits=...)`: the launch first emits
  those rows, in order, through the `emit` tool of its contraagent MCP server, as the
  coding agent does, which checks each one and appends it to the task's emitted rows log
  or refuses it; `writes_example()` emits the example of a row first, unless the task
  emitted one already;
* for a task whose kind asks flow code questions (`agent_task(asks=)`), `asks(question,
  then)`: the launch asks `question`, which is appended to the task's emitted rows log. With
  flow code's answer in the task's notices log, it goes on with the reply `then(answer)`
  returns (another `asks(...)` asks the next question); `answer` is the answer's JSON, or None
  when the run answered with no value. With none yet, it ends its turn: the task stops `asked`
  and waits for the answer, and then goes on with its next reply, which asks again to read it;
* `rate_limited(retry_after_s)`: a 429 (a quota refusal, with the cool-off it states), which
  moves the task to its next hop;
* a callable `(StubLaunch) -> reply`: decided per launch;
* a list or tuple of replies: one per reply of that task in a run, the last one repeating.

Script keys are a task key (`summarize-beta`) or a kind (`summarize`); the key
wins. A task with no reply scripted gets `default` (`StubAgent(default=...)`); with
none, its launch ends `error` and says so.

A **stub run** (`Pipeline(stub=StubAgent(...))`, `contraagent run --stub`) plays the
Python tasks too: a Python task's function does not run, and its reply is its
return value (`writes_nothing()`: no output; `fails()`: it raises), from the same
script; a callable reply is given a `StubTask`. The kinds in `execute` (names or
`fnmatch` patterns, `"*"` for every kind) run their functions as in any run. Flow code runs in a stub run as in any run.

A preflight's probe (the run table's `preflight`) completes on every route the stub plays; a
route the stub's `catalogue()` does not list is dropped as it is for a coding agent.

Under a name whose coding agent goes on with the launch when a stop hook objects
(Claude Code, Codex, omp, agy: `Backend.stop_hooks_file`), the stub does what that agent
does: once it has written its output it runs the Stop hooks of the launch's
plugins (their rendered `hooks/hooks.json`, `codex/hooks.json`, `omp/hooks.json` or `agy/hooks.json`,
with the agent's working directory and environment), and when one exits 2 it is sent
the hook's message and replies again in the same launch (`StubLaunch.in_round`). After
the first objection it sends the hooks `stop_hook_active` true, and it stops once the
objections reach the corrections the round has left (`CONTRAAGENT_CORRECTIONS_LEFT`),
even for a hook that reads neither. The
hooks run within the launch's `timeout_s`: a hook still running at its end is stopped
with the processes it started, and the launch ends with `Stop.TIMEOUT`. Under the other
names (opencode, pi) it stops, as those agents do.

A **process agent** (`ProcessAgent`) is a coding agent for what only a real process shows: a
cancel that stops a running launch, a launch that leaves processes behind, a run killed outright
and its resume. It runs as Claude Code runs: `agent.backends()` is `{"claude": ClaudeBackend}`
with the agent's own program in place of `claude`, so each launch starts in a process group of
its own, under the subreaper on Linux, is stopped and killed as a real one is, and speaks Claude
Code's wire. Routes name the agent `claude`. Its script maps a task key or a kind (the key wins)
to the `Acts` of each launch of the task, or to a list of them, one per launch, the last one
repeating; `default=` is the acts of a task with none, and with none a launch fails and says so:

    agent = ProcessAgent({
        "survey": [Acts().emits(Finding(id="a")).sleeps(600),       # stopped, or killed with the run
                   Acts().emits(Finding(id="b")).exits(Coverage(files=["a.py"]))],
        "probe": Acts().starts_child(session=True).ignores_term().sleeps(600),
    })
    report = Pipeline("pipeline.toml", backends=agent.backends()).run(flow)
    assert agent.alive() == []

The acts, in the order a launch does them:

* `sleeps(seconds)`;
* `starts_child(session=False, ignores_term=False)`: a child process that sleeps until it is
  ended, in the launch's process group, or with `session` in a session of its own, outside the
  group; with `ignores_term`, only SIGKILL ends it;
* `ignores_term()`: the launch ignores SIGTERM from then on, so a stop ends it only with SIGKILL;
* `emits(row)`: through the `emit` tool of contraagent's MCP server, which the launch starts
  from its MCP servers as Claude Code does, for a kind that emits rows;
* `asks(question)`: through the `ask` tool of the same server, for a kind that asks questions:
  with the answer there, the launch goes on; with none, it ends its turn, and the task stops
  `asked` and waits for it; the answer round is the task's next launch, whose acts ask the same
  question to read the answer;
* `takes_notices()`: the launch runs the `PostToolBatch` hooks of its plugins, as Claude Code
  does after a turn's tool calls, and contraagent's notice hooks hand it the notices sent to its
  task;
* `exits(output)`: it ends ok, first writing `output` where the call file says (a pydantic model
  or a JSON value as JSON, a `str` as it is, rows a list); `exits()` writes nothing;
* `fails(code=1)`: it ends with that exit status and no result line, so the launch stops `error`.

Once its acts ran out, a launch ends ok and writes nothing. Each launch notes what it did in the
agent's home (`home=`, a new temporary directory by default), which a run killed outright does
not take with it: `agent.launches` (`ProcessLaunch`) holds each launch's task, its number among
the task's launches in its run (`n`), its prompt, its process, process group and session, the
processes of the task's earlier launches still alive as it started (`alive_at_start`), the child
processes it started, what the `emit` tool answered, the answers to its questions, the notices it
was handed, each stop signal (`ProcessSignal`, with the reason the run's cancels log held for its
task as the signal came) and its exit status, None when a signal ended it. `agent.alive()` lists
the processes of every launch, children and MCP servers included, that still run. Two agents with
the same home number their launches together, so a test can kill a run started in another
process and resume it in its own. Linux and macOS only; only Linux has the subreaper, so on macOS
a child in a session of its own outlives its launch.

The **run steps** (`RunSteps`) are what flow code observes of a run, noted step by step as the
run makes them, with what the run answered, and the checkpoints its Python tasks make, for a test
that replays a run on a specification of its own flow and compares what each wrote. A step holds
what a replay needs of it, so the replay reads no file of the run. While it is entered, it notes the run steps of every
run of this process, one run at a time, its resumes and a run that resumes from another included,
each a `RunStep` (`RunSteps.steps`, in the order noted; `of(run_id)`, those of one run):

    def tally(run_dir: Path, step: RunStep) -> Any:          # a reader of the pipeline's own files
        path = run_dir / "pipeline" / "tally.json"
        return json.loads(path.read_text()) if path.exists() else None

    with RunSteps(readers={"tally": tally}, path="steps.jsonl") as noted:
        pipeline.run(flow, run_id="r")
        pipeline.run(flow, run_id="r", resume=True)
    assert [step.step for step in noted.of("r")][-1] == "end"

The steps (`RunStep.step`), named as the Lean description of a run names them
(`lean/Contraagent/Pipeline/Pipeline.lean`):

* `start`: the first invocation of a run begins, a run that resumes from none;
* `resume`: an invocation begins on what earlier ones left: a resume, or the first invocation of a
  run that resumes from another (`resumed_from`); `unfinished` names the tasks whose attempt the
  end of an earlier invocation cut, which it runs again; it and `start` name the run's first start
  and its chain's (`first_started_at`, `chain_started_at`, as `run.json` writes them) and the
  config file the invocation runs with: its
  path (`config_path`) and the SHA-256 of its tables as canonical JSON (`config_sha256`), which
  tells two configs apart and holds none of their values, credentials included;
* `call`: a task call of flow code created a task (`key`, `kind`, `unit`, `params` as JSON,
  `after`), or the run refused it (`error`);
* `notify`: flow code sent a task a notice (`key`, `text`, `notice_id`), or answered one of its
  questions (`key`, `question`, its number, and `value`, the answer as JSON): an answer is a notice
  of flow code;
* `cancel`: flow code cancelled a task (`key`, `reason`); `recorded` is what `Pending.cancel`
  returned: whether the cancel holds; `kept`, whether it holds in every later invocation, which it
  does not when its flow call had received a result that a resume redoes before it;
* `deadline`: flow code made a deadline (`seconds`), and the run gave it its time (`time`), from
  the clock, or on a resume the time it recorded;
* `started`: an attempt of a task started (`key`, `attempt`): the run wrote its in-flight marker as
  the task started, or as a fresh attempt followed the one before it;
* `finished`: an attempt of a task finished (`key`, `attempt`, `stop`, `ok`, `reason`): the run
  appended its journal row, before the result reaches flow code, if it does: the stop is the
  attempt's own, also when flow code gets the cancel in its place;
* `give`: the run gave flow code a task's next row (`key`, `row`, the row's number, `value`, the
  row as JSON), its next question (`key`, `question`, its number, `value`, the question as JSON),
  or its result (`stop`, `ok`, `reason`, `attempt`, and `output`, the output flow code gets as
  JSON), the cancel in place of the result of a task it cancelled;
* `arrival`: an `Arrivals` gave flow code its next item (`arrivals`, `place`, and `item` as
  `arrivals.jsonl` writes it);
* `checkpoint`: a Python task's function called `contraagent.checkpoint`: `key`, `attempt`,
  `fingerprint`, the task's, `checkpoint`, the name, `value`, the value it got as JSON,
  `from_record`, whether that value came from the record rather than from its `fn`, and `emitted`, of a kind that
  emits rows, how many rows the task's life held then, so that the rows numbered below it came
  before it, whenever the run gave them to flow code; a call whose `fn` raised, or whose value could
  not be recorded, has `error` and no value. Each attempt makes its own: a retry and a resume that
  runs the task again call it from the first, and get from the record each value an earlier call of
  the name and fingerprint got; a task a resume skips makes none;
* `end`: the invocation ended, at its flow's end (`cut` False), or cut by an interrupt, a signal or
  an error (`cut` True, `error`). A run killed outright notes no `end`: the `resume` that follows
  names what it cut.

The steps come in the order the run made them, those of its threads as they happened. Of one
task, a downstream project may rely on this order: its `started` steps come after the `call` that
created it; each attempt's `finished` comes after its `started`, and its checkpoints between the
two; a fresh attempt's `started` comes after the `finished` of the attempt before it; and the
`finished` of the attempt whose result flow code gets comes before the `give` of that result. The
rows a task emitted are given as the run's poll finds them, before or after the `finished` of the
attempt that emitted them, and all before the task's result. Not every step has its pair: a task a
resume skips (`give` of `skipped`) neither starts nor finishes, an attempt deferred before it
launched has no `finished` (the task starts again later, or flow code gets `deferred`), an attempt
that stops to wait for an answer goes on with no new `started`, and the `finished` of a task the
run cancelled while it was queued, or could not start (`launch_failed`), has no `started` before
it.

`flow_call` names the flow call whose code made a step, and `error` the exception flow code got of
it. A step is noted as the run makes it: a checkpoint in the thread of its task, at its place among
the steps of flow code, which do not wait for it, and in the order the checkpoints of its task were
recorded. A reader (`StepReader`, by its name in
`readers=`) runs after each step, inside it, before the run goes on, and the step holds what it
read (`RunStep.read`); it reads the files as they are then, with what the run's threads wrote
meanwhile. `path=` appends each step to a file as it is noted, one JSON object per line
(`RunStep.model_validate_json` reads one), so a run killed outright leaves the steps it made; a
recorder that appends to the file after such a kill ends the line the kill cut first, which is then
a line that reads as no step. The Lean check of contraagent's own runs watches the same steps where
the code makes them.

`contraagent docs testing` shows a flow tested on each.
"""

from contraagent._internal.public import publish
from contraagent._internal.testing.process import Acts, ProcessAgent, ProcessLaunch, ProcessSignal
from contraagent._internal.testing.steps import RunStep, RunSteps, StepReader
from contraagent._internal.testing.stub import (
    Reply,
    StubAgent,
    StubLaunch,
    StubTask,
    asks,
    fails,
    rate_limited,
    writes,
    writes_example,
    writes_nothing,
)

__all__ = [
    "Acts",
    "RunStep",
    "RunSteps",
    "ProcessAgent",
    "ProcessLaunch",
    "ProcessSignal",
    "Reply",
    "StubAgent",
    "StubLaunch",
    "StepReader",
    "StubTask",
    "asks",
    "fails",
    "rate_limited",
    "writes",
    "writes_nothing",
    "writes_example",
]

publish(__name__, __all__)
