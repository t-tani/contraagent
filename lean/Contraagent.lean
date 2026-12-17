import Contraagent.Pipeline.Pipeline.Steps

/-!
# What flow code may rely on, for another Lake project

The module a Lake project imports to state its own theorems on what a run of contraagent promises
flow code (`import Contraagent`). It imports `Contraagent/Pipeline/Pipeline/Steps.lean`, and with it
`Contraagent/Pipeline/Pipeline/Promises.lean` and every definition their theorems name. It adds
nothing of its own.

What flow code observes of a run is in the namespace `Contraagent` (`Steps.lean`), and a theorem of
another project speaks of a run in these words alone:

- A run up to some point (`RunSteps cfg`), with the run steps flow code observed (`RunSteps.steps`, of
  type `RunStep`, the steps `RunSteps` of `contraagent.testing` notes, by the same names). Every state
  an invocation reaches is the point of one (`RunSteps.of_reachable`).
- A task's start and end in the current invocation (`RunSteps.started`, `RunSteps.ended`), what flow
  code is given and gets (`RunSteps.delivered`, `RunSteps.gets`, `RunSteps.delivered_gets`), the
  tasks that run (`RunSteps.runningKeys`, `RunSteps.running`), the cancels the run holds
  (`RunSteps.cancelReason`, `RunSteps.cancelled`, `RunSteps.cancelledAtStart`), a resume after an
  end other than the flow's (`RunSteps.crashed`), a resume (`RunSteps.resumed`), and the invocation
  after another (`RunSteps.follows`).
- The promises in these words, each a theorem of `RunSteps` (`Steps.lean` lists them), and the
  assumption that the ids of each invocation do not collide (`RunSteps.Apart`).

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
