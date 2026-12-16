import Contraagent.Pipeline.Pipeline.Cancels
import Contraagent.Remote.Worker.Alone

/-!
# A task's processes on a worker stop before its end, and before a resume starts it again

`RunnerStops` (`Pipeline/Pipeline/Cancels.lean`) says that a process of a task's launches runs only
while the queue runs the task. Of the processes on the hosts of workers, this file proves it from
the descriptions of the worker (`Remote/Worker.lean`) and of its connection
(`Remote/Connection.lean`); it adds no state and no step.

The run's side of a worker (`WorkerClient.launch`, `remote/client.py`) returns a launch's outcome,
and the runner ends the task or starts its next attempt, only once the launch is over
(`HostPlay.LaunchOver`). Either the connection released it, as it does only on the worker's
`ended` (`ConnectionState.receive`), and the worker writes that only once the launch's group ended
or it refused the launch; or the connection was lost and the next worker took the file over,
killing what was left before its hello; or no hello came, and the lease and the kill grace passed.
It waits so after the run ends its connections (`WorkerClient.close`) too, when no hello can come.
Of a launch that is over, no group is alive (`HostPlay.LaunchOver.dead`). So when each process on a
worker's host is a process of a group of one of the invocation's launches there (`InLaunchGroups`),
and every launch of a task that does not run is over (`WaitsOver`), `RunnerStops` holds of the
processes on the workers' hosts (`runnerStops_workers`).

The run's process may end while a launch waits after a lost connection: a signal's teardown ends
it, or it is killed outright. Before the launch waits, the run writes into the task's in-flight
marker until when a process of the launch may run on the worker's host: the lease and the kill
grace after the loss (`ConnectionConfig.freeAfter`, `Run._note_lost`). A resume starts the task no
earlier (`resumeStart` of `Execution/Run.lean`, `Run._wait_lost`), and the launch is over then and
at every later time of the worker's host (`HostPlay.LaunchOver.resumed`): the task's next attempt,
on whatever route, never runs beside it. Across the two processes, the run's clock is the wall
clock, which the marker's times are of; `LeaseFacts.drift` bounds how far the worker's clock falls
behind it, a step of either clock included.

What it rests on, each a hypothesis of `runnerStops_workers`:

- The play of each worker's host is one `HostPlay` reaches (`HostPlay.Reachable`), which takes the
  operating system as `Remote/Worker/Alone.lean` names it: the kernel gives no other group the
  number of a live group, and a group the worker kills has no process alive after. It also takes
  that the coding agent cannot reach the worker; of a worker whose every launch is confined,
  `ConfinedReachable.host` (`Remote/Worker/Confined.lean`) proves this from H1 to H6.
- `InLaunchGroups`: a process stays in the group of its launch. A confined launch runs in a PID
  namespace of its own, whose first process is in the group, so the group stands for every
  process of it; a process of a launch that is not confined and leaves its group (`setsid`) is
  not in it.
- `WaitsOver`: `WorkerClient.launch` waits as said, also after the run ends its connections. This
  is the code of `remote/client.py` (the wait for `released`, and `_settle` after a lost
  connection), which no description holds; `tests/test_remote.py` checks it
  (`test_a_launch_the_run_ended_returns_once_its_agent_has_stopped`,
  `test_a_cut_connection_stops_the_agent_on_the_worker`,
  `test_a_launch_on_a_worker_out_of_reach_returns_once_its_lease_and_kill_grace_have_passed`,
  `test_a_resume_starts_a_task_whose_lost_launch_may_still_run_once_its_lease_and_kill_grace_have_passed`).
  Of a lease, it takes `LeaseFacts`: a frame's delivery, the clocks' drift and the worker's tick
  are bounded, and the kill grace covers them and the worker's kill time.

`HostPlay.LaunchOver.resumed` rests on the same play of the worker's host and on `LeaseFacts`. That
the marker holds the bound and that the resume waits for it is code: `_settle` tells the run
`free_after` of the loss on the wall clock, `Run._note_lost` writes it, `Run._stop_left` reads it as
the resume opens, and `Run._wait_lost` waits for it before the task's marker is written anew. The
last test above checks them.

Of a launch on the run's own host, `RunnerStops` is not proved here: the launch stops its group
and waits until no process of it is alive, which is code with tests (`LocalGroupStops` of
`Pipeline/Pipeline/Promises.lean`).
-/

namespace Contraagent

/-- A process stays in the group of its launch: each process of the task of `key` on a worker's
host (`there key` of them, as the outside answers) is a process of a live group that a worker of
that host started for one of the launches the invocation sent for the task (`launches key`: the
host, the worker's number and the launch's number). -/
def InLaunchGroups {W : Type} (hosts : W → HostPlay) (launches : Key → List (W × Nat × LaunchId))
    (there : Key → Nat) : Prop :=
  ∀ key, 0 < there key →
    ∃ l ∈ launches key, ∃ g, WorkerEvent.started l.2.1 l.2.2 g ∈ (hosts l.1).state.log ∧ g ∈ (hosts l.1).alive

namespace PipelineState

/-- `WorkerClient.launch` returns a launch's outcome only once the launch is over: of the task of a
key that does not run in `s`, every launch the invocation sent is over in the play of its worker's
host. -/
def WaitsOver {W : Type} (s : PipelineState) (hosts : W → HostPlay) (wc : W → WorkerConfig)
    (cc : W → ConnectionConfig) (launches : Key → List (W × Nat × LaunchId)) : Prop :=
  ∀ key, s.runs key = false → ∀ l ∈ launches key, HostPlay.LaunchOver (cc l.1) (wc l.1) l.2.1 l.2.2 (hosts l.1)

/-- The runner's promise, of the processes on workers' hosts: a process of the launches of the task
of a key runs there only while the queue runs the task. -/
theorem runnerStops_workers {s : PipelineState} {W : Type} {hosts : W → HostPlay} {wc : W → WorkerConfig}
    {cc : W → ConnectionConfig} {launches : Key → List (W × Nat × LaunchId)} {there : Key → Nat}
    (reach : ∀ w, HostPlay.Reachable (wc w) (hosts w)) (groups : InLaunchGroups hosts launches there)
    (waits : WaitsOver s hosts wc cc launches) : RunnerStops s there := by
  intro key pos
  cases runs : s.runs key with
  | true => rfl
  | false =>
    obtain ⟨l, mem, g, started, alive⟩ := groups key pos
    exact absurd alive ((waits key runs l mem).dead (reach l.1) started)

/-- The runner's promise of the processes on this host and of those on workers' hosts holds of them
together. -/
theorem RunnerStops.join {s : PipelineState} {here there : Key → Nat} (a : RunnerStops s here)
    (b : RunnerStops s there) : RunnerStops s fun key => here key + there key := by
  intro key pos
  simp only at pos
  rcases Nat.eq_zero_or_pos (here key) with zero | some
  · exact b key (by omega)
  · exact a key some

/-- info: 'Contraagent.PipelineState.runnerStops_workers' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms runnerStops_workers

end PipelineState

/-! ## A resume after the run's process ended while a launch waited -/

/-- A resume starts a task no earlier than the bound its marker holds. -/
theorem resumeStart_after (bound now : Time) : bound ≤ resumeStart (some bound) now :=
  Int.le_max_right now bound

/-- A launch an earlier invocation lost on a worker is over as a resume starts its task: the
invocation lost the connection of launch `id` of worker `inc` at `lostAt`, before the worker released
it, and wrote into the task's in-flight marker the bound `cc.freeAfter lostAt`; the resume, whose
runner takes the task at `now`, starts it at `resumeStart` of that bound, no earlier. The worker
last heard from the run at `heard`, ended its connection (`eof`) at `t0` once its lease had passed
with nothing heard, and killed what was left at its tick `t1`; `z` is a play of its host that
follows that tick when the tick came before the task starts, as every play from the task's start on
does. Then the launch is over in `z` (`LaunchOver.leased`): no process of it is alive
(`HostPlay.LaunchOver.dead`). -/
theorem HostPlay.LaunchOver.resumed {cc : ConnectionConfig} {c : WorkerConfig} (f : LeaseFacts cc c)
    {p q z : HostPlay} (rp : HostPlay.Reachable c p) {inc : Nat} {id : LaunchId} {lostAt heard t0 t1 now : Time}
    (delivered : heard ≤ lostAt + f.delay) (quiet : t0 ≤ heard + cc.lease + f.drift + f.tick) (late0 : p.clock ≤ t0)
    (between : HostPlay.Follows c (p.eof c t0 inc) q) (waited : t0 + c.killAfter ≤ t1)
    (ticked : t1 ≤ t0 + c.killAfter + f.drift + f.tick)
    (timeline : t1 ≤ resumeStart (some (cc.freeAfter lostAt)) now → HostPlay.Follows c (q.tick t1) z) :
    HostPlay.LaunchOver cc c inc id z :=
  .leased f rp delivered quiet late0 between waited ticked (resumeStart_after _ now) timeline

/-- info: 'Contraagent.HostPlay.LaunchOver.resumed' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms HostPlay.LaunchOver.resumed

end Contraagent
