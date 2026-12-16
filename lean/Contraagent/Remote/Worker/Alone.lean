import Contraagent.Remote.Worker.Host

/-!
# A launch on a worker ends before another attempt of its task can start there

What a worker guarantees toward the promise that at most one attempt of a task is alive at a
time, of the description of `Worker` beside the operating system of its host (`HostPlay`):

* `HostPlay.Reachable.ended_stopped`: a worker reports the end of a launch (`ended`) only once
  every process of the launch's group has exited, and no process of the group is alive at any
  later time.
* `HostPlay.Reachable.current_only`: every group alive is the group of a launch of the worker
  that holds the file of records.
* `HostPlay.Reachable.launch_alone`: when a worker starts a launch, no process of a launch of
  another worker is alive: of a worker whose connection was cut, or that died. The worker that
  starts killed them, and the code says hello, and so reads a launch, only after the operating
  system shows none of their processes alive. A run starts a launch of a task on a new
  connection only after that hello.
* `WorkerState.fresh_new`: the number that a worker takes as it starts (`fresh`) is no number
  of a worker the file holds, so a resumed run, whose process counts its connections from one
  again, is neither refused as a closed worker nor taken for a launch asked for before.
* `HostPlay.Reachable.lease_none_alive`: when the run loses a connection and no hello of a
  later one comes (the worker's host is out of reach), it starts another attempt of a task
  whose launch was on it only once the worker, which heard nothing for its lease and stopped
  its launches as at the end of its connection, has killed what was left; from then on no
  process of a launch of that worker is alive. It rests on `LeaseFacts`: a frame the run sent
  reaches the worker within a bound or never, the two clocks drift apart by a bounded amount
  over a lease and a kill, the worker ticks at a bounded period, and the run's kill grace
  covers these and the worker's kill time.

The theorems take the host's operating system as `HostPlay` does, which rests on these facts
of it:

* The kernel gives no other process group the number of a group while a process of the group
  exists, and the worker knows a group by its number and the start of its leader.
* A group the worker kills (`SIGKILL`) has no process alive after (`settle`). A worker that
  starts waits for this before its hello, so no launch of its connection is read before.
* A process stays in the group of its launch. A process that leaves it (`setsid`) is not
  described, and on a launch that is not confined it outlives the kill. A confined launch runs
  in a PID namespace of its own (bubblewrap's `--unshare-all`), whose first process is in the
  group: the kernel ends every process of the namespace when that process ends, and that
  process has ended only once they all have. So the group stands for every process of a
  confined launch, the session of its coding agent (`--new-session`) included.
* The coding agent cannot reach the worker, as `Worker/Host.lean` takes it.

A worker that dies takes no step: the groups it started stay alive in the description until
the next worker of the run starts and kills them. On the host, `--die-with-parent`
(`PR_SET_PDEATHSIG`) ends a confined launch with the worker's thread that started it, and the
watchdog of `live_processes` stops the other groups; no theorem needs either. No cgroup is
used.
-/

namespace Contraagent

namespace WorkerState

theorem le_foldr_max {l : List Nat} {n : Nat} (m : n ∈ l) : n ≤ l.foldr max 0 := by
  induction l with
  | nil => simp at m
  | cons x xs ih =>
    simp only [List.foldr_cons]
    rcases List.mem_cons.mp m with rfl | m
    · exact Nat.le_max_left _ _
    · exact Nat.le_trans (ih m) (Nat.le_max_right _ _)

/-- A worker that takes the number `fresh` gives does not hold the file yet, was never closed,
was asked for no launch, and has no record. -/
theorem fresh_new (s : WorkerState) :
    s.fresh ≠ s.current ∧ s.fresh ∉ s.closed ∧ (∀ id, (s.fresh, id) ∉ s.seen) ∧
      ∀ r ∈ s.records, r.incarnation ≠ s.fresh := by
  have below : ∀ n ∈ s.current :: s.closed ++ s.seen.map (·.1) ++ s.records.map (·.incarnation),
      n < s.fresh := fun n m => Nat.lt_succ_of_le (le_foldr_max m)
  refine ⟨?_, ?_, ?_, ?_⟩
  · intro e
    exact Nat.lt_irrefl _ (e ▸ below s.current (by simp))
  · intro m
    exact Nat.lt_irrefl _ (below s.fresh (by simp [m]))
  · intro id m
    exact Nat.lt_irrefl _ (below s.fresh (by simp only [List.mem_append, List.mem_map]; exact .inl (.inr ⟨_, m, rfl⟩)))
  · intro r m e
    exact Nat.lt_irrefl _ (e ▸ below r.incarnation (by simp only [List.mem_append, List.mem_map]; exact .inr ⟨r, m, rfl⟩))

end WorkerState

namespace HostPlay

/-- Every group alive is the group of a record of the worker that holds the file. -/
def CurrentOnly (p : HostPlay) : Prop :=
  ∀ g ∈ p.alive, ∃ r ∈ p.state.records, r.group = g ∧ r.incarnation = p.state.current

/-- A step that ends groups and keeps the record of each group still alive, its group and its
worker, and the worker that holds the file, keeps `CurrentOnly`. -/
theorem CurrentOnly.keep {p q : HostPlay} (h : p.CurrentOnly) (sub : ∀ g ∈ q.alive, g ∈ p.alive)
    (kept : ∀ r ∈ p.state.records, r.group ∈ q.alive →
      ∃ r' ∈ q.state.records, r'.group = r.group ∧ r'.incarnation = r.incarnation)
    (current : q.state.current = p.state.current) : q.CurrentOnly := by
  intro g m
  obtain ⟨r, rm, rg, ri⟩ := h g (sub g m)
  obtain ⟨r', rm', rg', ri'⟩ := kept r rm (rg ▸ m)
  exact ⟨r', rm', rg'.trans rg, ri'.trans (ri.trans current.symm)⟩

/-- A record whose time to be killed was set keeps its group and its worker. -/
theorem terminated_kept {c : WorkerConfig} {now : Time} {mine : WorkerRecord → Bool} {rs : List WorkerRecord}
    {r : WorkerRecord} (m : r ∈ rs) :
    ∃ r' ∈ rs.map (fun r => if mine r then r.terminate c now else r), r'.group = r.group ∧ r'.incarnation = r.incarnation := by
  refine ⟨if mine r then r.terminate c now else r, List.mem_map.mpr ⟨r, m, rfl⟩, ?_⟩
  split <;> simp [WorkerRecord.terminate]

theorem CurrentOnly.step {c : WorkerConfig} {p q : HostPlay} (s : Safe c p) (h : p.CurrentOnly)
    (step : Step c p q) : q.CurrentOnly := by
  cases step with
  | start now inc _ =>
    intro g m
    rw [start_none_alive s now inc] at m
    simp at m
  | launch now inc id workspace _ =>
    by_cases dup : p.state.seen.contains (inc, id) = true
    · have e : p.state.launch inc id workspace p.nextGroup = (false, p.state) := by
        unfold WorkerState.launch
        rw [ite_eq_left_of_eq_true _ _ (eq_true dup)]
      simpa only [CurrentOnly, HostPlay.launch, e, Bool.false_eq_true, ↓reduceIte] using h
    · by_cases refuse : (inc != p.state.current || p.state.closed.contains inc ||
          p.state.records.any (·.workspace == workspace)) = true
      · have e : p.state.launch inc id workspace p.nextGroup =
            (false, { p.state with seen := (inc, id) :: p.state.seen, log := .refused inc id :: p.state.log }) := by
          unfold WorkerState.launch
          rw [ite_eq_right_of_eq_false _ _ (eq_false dup), ite_eq_left_of_eq_true _ _ (eq_true refuse)]
        simpa only [CurrentOnly, HostPlay.launch, e, Bool.false_eq_true, ↓reduceIte] using h
      · have e : p.state.launch inc id workspace p.nextGroup =
            (true, { p.state with
              seen := (inc, id) :: p.state.seen
              records := p.state.records ++ [{ incarnation := inc, id, workspace, group := p.nextGroup }]
              log := .started inc id p.nextGroup :: p.state.log }) := by
          unfold WorkerState.launch
          rw [ite_eq_right_of_eq_false _ _ (eq_false dup), ite_eq_right_of_eq_false _ _ (eq_false refuse)]
        have holds : inc = p.state.current := by
          simp only [Bool.or_eq_true, bne_iff_ne, ne_eq, not_or, Decidable.not_not] at refuse
          exact refuse.1.1
        simp only [CurrentOnly, HostPlay.launch, e, ↓reduceIte]
        intro g m
        rcases List.mem_cons.mp m with rfl | m
        · exact ⟨_, List.mem_append_right _ (List.mem_singleton_self _), rfl, holds⟩
        · obtain ⟨r, rm, rg, ri⟩ := h g m
          exact ⟨r, List.mem_append_left _ rm, rg, ri⟩
  | cancel now inc id _ =>
    exact h.keep (fun _ m => settle_alive_sub m) (fun r m _ => terminated_kept m) rfl
  | eof now inc _ =>
    exact h.keep (fun _ m => settle_alive_sub m) (fun r m _ => terminated_kept m) rfl
  | tick now _ =>
    exact h.keep (fun _ m => settle_alive_sub m) (fun r m _ => ⟨r, m, rfl, rfl⟩) rfl
  | reap now inc _ =>
    refine h.keep (fun _ m => settle_alive_sub m) (fun r m ma => ⟨r, ?_, rfl, rfl⟩) rfl
    have shown : p.readAlive r.group = true := by simp [readAlive, settle_alive_sub ma]
    simp only [HostPlay.reap, settle, WorkerState.reap, List.mem_filter]
    exact ⟨m, by simp [shown]⟩
  | exit now g _ =>
    exact h.keep (fun _ m => List.mem_of_mem_erase m) (fun r m _ => ⟨r, m, rfl, rfl⟩) rfl

theorem Follows.currentOnly {c : WorkerConfig} {p q : HostPlay} (s : Safe c p) (h : p.CurrentOnly)
    (f : Follows c p q) : q.CurrentOnly := by
  induction f with
  | refl => exact h
  | step f step ih => exact ih.step (Follows.safe s f) step

/-- Every group alive is the group of a launch of the worker that holds the file. -/
theorem Reachable.current_only {c : WorkerConfig} {p : HostPlay} (r : Reachable c p) : p.CurrentOnly := by
  obtain ⟨clock, f⟩ := r
  exact f.currentOnly (Safe.init c clock) (by intro g m; simp at m)

/-- No process of a launch of a worker other than the one that holds the file is alive. -/
theorem Reachable.others_dead {c : WorkerConfig} {p : HostPlay} (r : Reachable c p) {inc : Nat} {id : LaunchId}
    {g : GroupId} (started : WorkerEvent.started inc id g ∈ p.state.log) (other : inc ≠ p.state.current) :
    g ∉ p.alive := by
  intro m
  obtain ⟨x, xm, xg, xi⟩ := r.current_only g m
  have s := r.safe
  have same := s.groupOnce inc id x.incarnation x.id g started (xg ▸ s.recordStarted x xm)
  exact other (same.1.trans xi)

/-- When a worker starts a launch, no process of a launch that another worker started is alive:
of a worker whose connection was cut, or that died. -/
theorem Reachable.launch_alone {c : WorkerConfig} {p : HostPlay} (r : Reachable c p) {now : Time}
    (later : p.clock ≤ now) {inc : Nat} {id : LaunchId} {workspace : String}
    (starts : (p.state.launch inc id workspace p.nextGroup).1 = true) :
    ∀ i d g, WorkerEvent.started i d g ∈ (p.launch now inc id workspace).state.log → i ≠ inc →
      g ∉ (p.launch now inc id workspace).alive := by
  have holds : inc = p.state.current := by
    unfold WorkerState.launch at starts
    split at starts
    · simp at starts
    · split at starts
      · simp at starts
      · rename_i refuse
        simp only [Bool.or_eq_true, bne_iff_ne, ne_eq, not_or, Decidable.not_not] at refuse
        exact refuse.1.1
  have rq : Reachable c (p.launch now inc id workspace) := r.follows (.step .refl (.launch now inc id workspace later))
  have current : (p.launch now inc id workspace).state.current = p.state.current := by
    unfold HostPlay.launch WorkerState.launch
    split
    · rfl
    · split <;> rfl
  intro i d g m other
  exact rq.others_dead m (by rw [current, ← holds]; exact other)

/-! ## A connection the run lost, and the worker's lease -/

/-- What the run takes of the transport, the two clocks and the worker's ticks when it loses a
connection: a frame the run sent reaches the worker at most `delay` after the run lost the
connection, or never; the worker's clock falls behind the run's by at most `drift` over a lease
and a kill; the worker looks at its clock at least every `tick`; and the run's kill grace covers
them and the worker's kill time. -/
structure LeaseFacts (cc : ConnectionConfig) (c : WorkerConfig) where
  delay : Duration
  drift : Duration
  tick : Duration
  covers : delay + c.killAfter + 2 * (drift + tick) ≤ cc.killGrace

/-- A run that lost the connection to worker `inc` at `lostAt` starts another attempt of a task
whose launch was on it at `start`, no earlier than `freeAfter lostAt`. The worker last heard
from the run at `heard`, ended its connection (`eof`) at `t0` once its lease had passed with
nothing heard, and killed what was left at the tick `t1`. Then that tick came before the new
attempt starts, and from that tick on no process of a launch of the worker is alive: the new
attempt never runs beside the old one. -/
theorem Reachable.lease_none_alive {cc : ConnectionConfig} {c : WorkerConfig} (f : LeaseFacts cc c) {p : HostPlay}
    (r : Reachable c p) {inc : Nat} {lostAt heard t0 t1 start : Time} (delivered : heard ≤ lostAt + f.delay)
    (leased : t0 ≤ heard + cc.lease + f.drift + f.tick) (late0 : p.clock ≤ t0) {q : HostPlay}
    (between : Follows c (p.eof c t0 inc) q) (waited : t0 + c.killAfter ≤ t1)
    (ticked : t1 ≤ t0 + c.killAfter + f.drift + f.tick) {z : HostPlay} (after : Follows c (q.tick t1) z)
    (free : cc.freeAfter lostAt ≤ start) :
    t1 ≤ start ∧ ∀ id g, WorkerEvent.started inc id g ∈ z.state.log → g ∉ z.alive := by
  refine ⟨?_, r.eof_none_alive late0 inc between waited after⟩
  have covers : f.delay + c.killAfter + 2 * (f.drift + f.tick) ≤ cc.killGrace := f.covers
  have free' : lostAt + cc.lease + cc.killGrace ≤ start := free
  simp only [Time, Duration] at *
  omega

/-- A worker reports the end of a launch only once every process of the launch's group has
exited, and none of them is alive at any later time. -/
theorem Reachable.ended_stopped {c : WorkerConfig} {p : HostPlay} (r : Reachable c p) {inc : Nat} {id : LaunchId}
    {g : GroupId} (started : WorkerEvent.started inc id g ∈ p.state.log)
    (ended : WorkerEvent.ended inc id ∈ p.state.log) {q : HostPlay} (after : Follows c p q) : g ∉ q.alive :=
  (after.keepsDead (r.safe.startedBelow inc id g started) (r.ended_dead started ended)).2

/-- info: 'Contraagent.HostPlay.Reachable.launch_alone' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.launch_alone

/-- info: 'Contraagent.HostPlay.Reachable.lease_none_alive' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.lease_none_alive

end HostPlay

end Contraagent
