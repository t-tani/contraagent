import Contraagent.Pipeline.Pipeline.Order
import Contraagent.Runs.Checkpoints.Found

/-!
# What flow code may rely on, for another Lake project

The module a Lake project imports to state its own theorems on what a run of contraagent promises
flow code (`import Contraagent`). It imports `Contraagent/Pipeline/Pipeline/Order.lean`, and with it
`Contraagent/Pipeline/Pipeline/Steps.lean`, `Contraagent/Pipeline/Pipeline/Promises.lean` and every
definition their theorems name, and `Contraagent/Runs/Checkpoints/Found.lean`, what the checkpoints of
a Python task decide. It adds nothing of its own.

What flow code observes of a run is in the namespace `Contraagent` (`Steps.lean`), and a theorem of
another project speaks of a run in these words alone:

- A run up to some point (`ObservedRun cfg`), with the run steps flow code observed (`ObservedRun.steps`, of
  type `RunStep`, the steps `RunSteps` of `contraagent.testing` notes, by the same names), and those of
  its current invocation (`ObservedRun.current`). Every state an invocation reaches is the point of one
  (`ObservedRun.of_reachable`), and a point reached from another is a later point of the same run
  (`ObservedRun.Later`), of the same invocation or not (`ObservedRun.Within`).
- The start and the finish of an attempt in the current invocation (`ObservedRun.started`,
  `ObservedRun.ended`), a task a resume skipped (`ObservedRun.skipped`), what flow code is given and gets
  (`ObservedRun.delivered`, `ObservedRun.gets`, `ObservedRun.delivered_gets`), the tasks that run
  (`ObservedRun.runningKeys`, `ObservedRun.running`), the cancels the run holds (`ObservedRun.cancelReason`,
  `ObservedRun.cancelled`, `ObservedRun.cancelledAtStart`), a resume after an end other than the flow's
  (`ObservedRun.crashed`), a resume (`ObservedRun.resumed`), the invocation after another
  (`ObservedRun.follows`), and the run's starts its `start` and `resume` steps name (`ObservedRun.starts`).
- The promises in these words, each a theorem of `ObservedRun` (`Steps.lean` lists them, and
  `Order.lean` adds the order of a task's `finished` and the `give` of its result), and the assumption
  that the ids of each invocation do not collide (`ObservedRun.Apart`).
- The checkpoints of a Python task, each a `checkpoint` step: once one gave a value, every later
  `checkpoint` step of the same task, name and fingerprint gives it from the record
  (`ObservedRun.checkpoint_from_record`), and one that raised recorded nothing (`ObservedRun.checkpoint_raised`).

The description of a run itself, which those words are defined by, is in the same namespace:

- A run: its configuration (`PipelineConfig`), what the outside answers in a step (`PipelineEnv`) and
  its state (`PipelineState`). The states of a run are those an invocation reaches
  (`PipelineState.Reachable cfg began ids s`), from the run's first state (`PipelineState.initial`) or
  the state a resume made (`PipelineState.resume`), of the same run or, `taken`, of a new run that
  resumes from it; the invocations before it are `PipelineState.Invocations cfg done began`.
- The run's logs as flow code sees them, each a function of the state: the notices of a task
  (`PipelineState.noticesOf`), its emitted rows and questions (`PipelineState.emittedOf`), the
  cancels (`PipelineState.cancelOf`), the spend log (`PipelineState.spendOf`), the arrivals log
  (`PipelineState.arrivals`, read with `recordOf`), each key's last journal row as the invocation
  began (`PipelineState.lastRows`), the results the flow driver keeps or gave flow code
  (`FlowDriverState.resultsOf`), the rows it gave (`FlowDriverState.rowsGiven`), and the outcome of a
  notice of flow code (`PipelineState.outcomeOf`, as the run knows it `PipelineState.knownOutcome`).
- The promises, each a theorem of `PipelineState.Promises` (`Promises.lean` lists them).
- What the promises assume of the outside, each under one name: `IdsApart`, `LocalGroupStops`,
  `MeteredTrue`, `ReportsTrue`, `Spends`, `FlowDecides`, the facts of a worker's host
  (`InLaunchGroups`, `PipelineState.WaitsOver`, `HostPlay.LeaseFacts`) and of a confined launch (H1 to H6:
  `KernelEnforces`, `KernelEnforcesActs`, `MeasuredAsSeen`, `NoOutsideActs`, `EgressResolves`,
  `BwrapMounts`, `WorkerAsInstalled`).

`src/contraagent/docs/compatibility.md` lists these names as the public names of this package,
and says when a release may change them.
-/
