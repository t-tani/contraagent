import Contraagent.Remote.Worker

/-!
# A worker leaves one launch alive in a working directory, and none once its connection ends

Of the description of `Worker`, beside the operating system of its host:

* `HostPlay.Reachable.workspace_alone`: in each working directory, at most one group the
  workers started is alive.
* `HostPlay.Reachable.started_once`: a worker starts each launch once at most, however often
  its connection asks.
* `HostPlay.Reachable.ended_dead`: when a worker has told its connection that a launch ended,
  no process of the launch's group is alive, then or later. So a launch the connection
  released (`ConnectionState.receive`) has nothing left running.
* `HostPlay.start_none_alive`: a worker that starts leaves no group of the run alive: those of
  a worker before it, whose connection was cut or that was killed, are killed.
* `HostPlay.Reachable.eof_none_alive`: once a worker's connection has ended, a tick
  `killAfter` later or more leaves no group it started alive, then or later.

The theorems take the host's operating system as `HostPlay` does: a group it starts has a
number no group had before; a group ends on its own at any time (`exit`); and a group the
worker kills (`SIGKILL`) has no process alive after (`settle`). That last holds of a group
whose processes stay in it: a process that leaves its group (`setsid`) is not described.

They also take it that the coding agent cannot reach the worker: it cannot stop or change the
worker's process, change or remove the file of records, or write to the worker's connection.
`HostPlay` has no such step. That holds when the worker is outside what holds the agent: the
agent runs as another user of the host, in a cgroup the worker made, or in a container or a
virtual machine the worker starts. Where the worker and the agent run as one user in one
place, it does not hold, and what is left is what `Connection` and `Mirror` prove whatever
the worker sends. For a worker whose every launch is confined, `Worker/Confined.lean` proves it
from the plans the worker makes and the assumptions of `Confine/Assumptions.lean`.
-/

namespace Contraagent

/-- The groups a log shows killed. -/
def killedIn (log : List WorkerEvent) : List GroupId :=
  log.filterMap fun
    | .kill g => some g
    | _ => none

/-- Whether an event is the start of launch `id` of worker `inc`. -/
def WorkerEvent.startOf (inc : Nat) (id : LaunchId) : WorkerEvent → Bool
  | .started i d _ => i == inc && d == id
  | _ => false

/-- How many starts of launch `id` of worker `inc` a log shows. -/
def launchStarts (inc : Nat) (id : LaunchId) (log : List WorkerEvent) : Nat :=
  log.countP (WorkerEvent.startOf inc id)

/-- The workers of a run on one host beside the host's operating system: the groups alive, the
number of the next group it starts, and the time of the latest step. -/
structure HostPlay where
  state : WorkerState := {}
  alive : List GroupId := []
  nextGroup : GroupId := 0
  clock : Time := 0

namespace HostPlay

/-- What the operating system shows of a group: alive or not. -/
def readAlive (p : HostPlay) (g : GroupId) : Bool :=
  p.alive.contains g

/-- The play once a method left `s`, at `now`: the operating system has ended every group the
log shows killed. -/
def settle (p : HostPlay) (now : Time) (s : WorkerState) : HostPlay :=
  { p with state := s, alive := p.alive.filter (fun g => !(killedIn s.log).contains g), clock := now }

/-- `start` of worker `inc`, at `now`. -/
def start (p : HostPlay) (now : Time) (inc : Nat) : HostPlay :=
  p.settle now (p.state.start inc p.readAlive)

/-- `launch` of worker `inc`, at `now`: the operating system gives the next group number. -/
def launch (p : HostPlay) (now : Time) (inc : Nat) (id : LaunchId) (workspace : String) : HostPlay :=
  { p with
    state := (p.state.launch inc id workspace p.nextGroup).2
    alive := if (p.state.launch inc id workspace p.nextGroup).1 then p.nextGroup :: p.alive else p.alive
    nextGroup := p.nextGroup + 1
    clock := now }

/-- `cancel` of worker `inc`, at `now`. -/
def cancel (c : WorkerConfig) (p : HostPlay) (now : Time) (inc : Nat) (id : LaunchId) : HostPlay :=
  p.settle now (p.state.cancel c now inc id)

/-- `eof` of worker `inc`, at `now`. -/
def eof (c : WorkerConfig) (p : HostPlay) (now : Time) (inc : Nat) : HostPlay :=
  p.settle now (p.state.eof c now inc)

/-- `tick`, at `now`. -/
def tick (p : HostPlay) (now : Time) : HostPlay :=
  p.settle now (p.state.tick now p.readAlive)

/-- `reap` of worker `inc`, at `now`. -/
def reap (p : HostPlay) (now : Time) (inc : Nat) : HostPlay :=
  p.settle now (p.state.reap inc p.readAlive)

/-- A group ends on its own, at `now`. -/
def exit (p : HostPlay) (now : Time) (g : GroupId) : HostPlay :=
  { p with alive := p.alive.erase g, clock := now }

/-- One step: a method of a worker, or the end of a group, at a time that does not go back. -/
inductive Step (c : WorkerConfig) (p : HostPlay) : HostPlay → Prop
  | start (now : Time) (inc : Nat) : p.clock ≤ now → Step c p (p.start now inc)
  | launch (now : Time) (inc : Nat) (id : LaunchId) (workspace : String) :
      p.clock ≤ now → Step c p (p.launch now inc id workspace)
  | cancel (now : Time) (inc : Nat) (id : LaunchId) : p.clock ≤ now → Step c p (p.cancel c now inc id)
  | eof (now : Time) (inc : Nat) : p.clock ≤ now → Step c p (p.eof c now inc)
  | tick (now : Time) : p.clock ≤ now → Step c p (p.tick now)
  | reap (now : Time) (inc : Nat) : p.clock ≤ now → Step c p (p.reap now inc)
  | exit (now : Time) (g : GroupId) : p.clock ≤ now → Step c p (p.exit now g)

/-- The plays that follow `p`. -/
inductive Follows (c : WorkerConfig) (p : HostPlay) : HostPlay → Prop
  | refl : Follows c p p
  | step {q r : HostPlay} : Follows c p q → Step c q r → Follows c p r

/-- The plays that follow a host where no worker of the run has started. -/
def Reachable (c : WorkerConfig) (p : HostPlay) : Prop :=
  ∃ clock : Time, Follows c { clock := clock } p

theorem Follows.trans {c : WorkerConfig} {p q r : HostPlay} (pq : Follows c p q) (qr : Follows c q r) :
    Follows c p r := by
  induction qr with
  | refl => exact pq
  | step _ step ih => exact .step ih step

theorem Reachable.follows {c : WorkerConfig} {p q : HostPlay} (r : Reachable c p) (f : Follows c p q) :
    Reachable c q := by
  obtain ⟨clock, start⟩ := r
  exact ⟨clock, start.trans f⟩

/-- What every reachable play keeps. Every group number is below the next; the groups alive
are distinct and each is a record's, and the records' groups are distinct; each record's
start is in the log, and each record, and each launch the log shows ended, was asked for; a
group is started once, and each launch of a worker once at most, and only once asked for; no
two records share a working directory; a record's time to be killed is at most `killAfter`
after the play's clock; and the group of a launch the log shows ended is not alive. -/
structure Safe (c : WorkerConfig) (p : HostPlay) : Prop where
  aliveBelow : ∀ g ∈ p.alive, g < p.nextGroup
  recordsBelow : ∀ r ∈ p.state.records, r.group < p.nextGroup
  startedBelow : ∀ inc id g, WorkerEvent.started inc id g ∈ p.state.log → g < p.nextGroup
  aliveNodup : p.alive.Nodup
  groupsNodup : (p.state.records.map (·.group)).Nodup
  aliveRecorded : ∀ g ∈ p.alive, ∃ r ∈ p.state.records, r.group = g
  recordStarted : ∀ r ∈ p.state.records, WorkerEvent.started r.incarnation r.id r.group ∈ p.state.log
  recordSeen : ∀ r ∈ p.state.records, p.state.seen.contains (r.incarnation, r.id) = true
  endedSeen : ∀ inc id, WorkerEvent.ended inc id ∈ p.state.log → p.state.seen.contains (inc, id) = true
  groupOnce : ∀ i1 d1 i2 d2 g, WorkerEvent.started i1 d1 g ∈ p.state.log →
    WorkerEvent.started i2 d2 g ∈ p.state.log → i1 = i2 ∧ d1 = d2
  startsOnce : ∀ inc id, launchStarts inc id p.state.log ≤ if p.state.seen.contains (inc, id) then 1 else 0
  workspacesOnce : ∀ w, p.state.records.countP (·.workspace == w) ≤ 1
  killAtBound : ∀ r ∈ p.state.records, ∀ t, r.killAt = some t → t ≤ p.clock + c.killAfter
  endedDead : ∀ inc id g, WorkerEvent.started inc id g ∈ p.state.log →
    WorkerEvent.ended inc id ∈ p.state.log → g ∉ p.alive

theorem Safe.init (c : WorkerConfig) (clock : Time) : Safe c { clock := clock } where
  aliveBelow := by simp
  recordsBelow := by simp
  startedBelow := by simp
  aliveNodup := by simp
  groupsNodup := by simp
  aliveRecorded := by simp
  recordStarted := by simp
  recordSeen := by simp
  endedSeen := by simp
  groupOnce := by simp
  startsOnce := by simp [launchStarts]
  workspacesOnce := by simp
  killAtBound := by simp
  endedDead := by simp

/-- An event that is neither a start nor an end of a launch. -/
def _root_.Contraagent.WorkerEvent.quiet : WorkerEvent → Bool
  | .started .. => false
  | .ended .. => false
  | _ => true

theorem settle_alive_sub {p : HostPlay} {now : Time} {s : WorkerState} {g : GroupId}
    (mem : g ∈ (p.settle now s).alive) : g ∈ p.alive :=
  (List.mem_filter.mp mem).1

theorem settle_alive_nodup {p : HostPlay} (now : Time) (s : WorkerState) (h : p.alive.Nodup) :
    (p.settle now s).alive.Nodup :=
  h.filter _

theorem mem_quiet_append {new log : List WorkerEvent} (quiet : ∀ e ∈ new, e.quiet = true) {e : WorkerEvent}
    (loud : e.quiet = false) (mem : e ∈ new ++ log) : e ∈ log := by
  rcases List.mem_append.mp mem with m | m
  · rw [quiet e m] at loud; exact absurd loud (by decide)
  · exact m

theorem launchStarts_quiet_append {new log : List WorkerEvent} (quiet : ∀ e ∈ new, e.quiet = true) (inc : Nat)
    (id : LaunchId) : launchStarts inc id (new ++ log) = launchStarts inc id log := by
  unfold launchStarts
  rw [List.countP_append]
  have : new.countP (WorkerEvent.startOf inc id) = 0 := by
    rw [List.countP_eq_zero]
    intro e m
    have q := quiet e m
    cases e <;> simp_all [WorkerEvent.quiet, WorkerEvent.startOf]
  omega

/-- A method that starts no launch, ends none, and changes no record's launch keeps what every
reachable play keeps. -/
theorem Safe.quietStep {c : WorkerConfig} {p : HostPlay} (h : Safe c p) {now : Time}
    (s' : WorkerState) (new : List WorkerEvent) (quiet : ∀ e ∈ new, e.quiet = true)
    (f : WorkerRecord → WorkerRecord)
    (keeps : ∀ r, (f r).incarnation = r.incarnation ∧ (f r).id = r.id ∧ (f r).workspace = r.workspace ∧
      (f r).group = r.group)
    (killed : ∀ r ∈ p.state.records, ∀ t, (f r).killAt = some t → t ≤ now + c.killAfter)
    (log : s'.log = new ++ p.state.log) (records : s'.records = p.state.records.map f)
    (seen : s'.seen = p.state.seen) : Safe c (p.settle now s') where
  aliveBelow := fun g m => h.aliveBelow g (settle_alive_sub m)
  recordsBelow := by
    intro r m
    simp only [settle, records] at m ⊢
    obtain ⟨x, xm, rfl⟩ := List.mem_map.mp m
    rw [(keeps x).2.2.2]
    exact h.recordsBelow x xm
  startedBelow := by
    intro inc id g m
    simp only [settle, log] at m
    exact h.startedBelow inc id g (mem_quiet_append quiet rfl m)
  aliveNodup := settle_alive_nodup now s' h.aliveNodup
  groupsNodup := by
    simp only [settle, records, List.map_map]
    have : (WorkerRecord.group ∘ f) = WorkerRecord.group := by
      funext r; exact (keeps r).2.2.2
    rw [this]
    exact h.groupsNodup
  aliveRecorded := by
    intro g m
    obtain ⟨r, rm, rg⟩ := h.aliveRecorded g (settle_alive_sub m)
    refine ⟨f r, ?_, by rw [(keeps r).2.2.2]; exact rg⟩
    simp only [settle, records]
    exact List.mem_map_of_mem rm
  recordStarted := by
    intro r m
    simp only [settle, records, log] at m ⊢
    obtain ⟨x, xm, rfl⟩ := List.mem_map.mp m
    obtain ⟨ki, kd, _, kg⟩ := keeps x
    rw [ki, kd, kg]
    exact List.mem_append_right _ (h.recordStarted x xm)
  recordSeen := by
    intro r m
    simp only [settle, records, seen] at m ⊢
    obtain ⟨x, xm, rfl⟩ := List.mem_map.mp m
    obtain ⟨ki, kd, _, _⟩ := keeps x
    rw [ki, kd]
    exact h.recordSeen x xm
  endedSeen := by
    intro inc id m
    simp only [settle, log, seen] at m ⊢
    exact h.endedSeen inc id (mem_quiet_append quiet rfl m)
  groupOnce := by
    intro i1 d1 i2 d2 g m1 m2
    simp only [settle, log] at m1 m2
    exact h.groupOnce i1 d1 i2 d2 g (mem_quiet_append quiet rfl m1) (mem_quiet_append quiet rfl m2)
  startsOnce := by
    intro inc id
    simp only [settle, log, seen]
    rw [launchStarts_quiet_append quiet]
    exact h.startsOnce inc id
  workspacesOnce := by
    intro w
    simp only [settle, records]
    rw [List.countP_map]
    have : ((fun r : WorkerRecord => r.workspace == w) ∘ f) = (fun r => r.workspace == w) := by
      funext r; simp [(keeps r).2.2.1]
    rw [this]
    exact h.workspacesOnce w
  killAtBound := by
    intro r m t at_
    simp only [settle, records] at m ⊢
    obtain ⟨x, xm, rfl⟩ := List.mem_map.mp m
    exact killed x xm t at_
  endedDead := by
    intro inc id g ms me
    simp only [settle, log] at ms me
    intro ma
    exact h.endedDead inc id g (mem_quiet_append quiet rfl ms) (mem_quiet_append quiet rfl me) (settle_alive_sub ma)

theorem quiet_kills (rs : List WorkerRecord) : ∀ e ∈ (rs.map fun r => WorkerEvent.kill r.group).reverse, e.quiet = true := by
  intro e m
  simp only [List.mem_reverse, List.mem_map] at m
  obtain ⟨r, _, rfl⟩ := m
  rfl

theorem quiet_terms (rs : List WorkerRecord) : ∀ e ∈ (rs.map fun r => WorkerEvent.term r.group).reverse, e.quiet = true := by
  intro e m
  simp only [List.mem_reverse, List.mem_map] at m
  obtain ⟨r, _, rfl⟩ := m
  rfl

theorem Safe.keptKillAt {c : WorkerConfig} {p : HostPlay} (h : Safe c p) {now : Time} (later : p.clock ≤ now) :
    ∀ r ∈ p.state.records, ∀ t, r.killAt = some t → t ≤ now + c.killAfter := by
  intro r m t at_
  exact Int.le_trans (h.killAtBound r m t at_) (Int.add_le_add_right later _)

theorem Safe.start {c : WorkerConfig} {p : HostPlay} (h : Safe c p) {now : Time} (later : p.clock ≤ now)
    (inc : Nat) : Safe c (p.start now inc) :=
  h.quietStep _ _ (quiet_kills _) id (fun _ => ⟨rfl, rfl, rfl, rfl⟩) (h.keptKillAt later) rfl
    (by simp [WorkerState.start]) rfl

theorem Safe.tick {c : WorkerConfig} {p : HostPlay} (h : Safe c p) {now : Time} (later : p.clock ≤ now) :
    Safe c (p.tick now) :=
  h.quietStep _ _ (quiet_kills _) id (fun _ => ⟨rfl, rfl, rfl, rfl⟩) (h.keptKillAt later) rfl
    (by simp [WorkerState.tick]) rfl

theorem terminate_killAt {c : WorkerConfig} {p : HostPlay} (h : Safe c p) {now : Time} (later : p.clock ≤ now)
    {r : WorkerRecord} (m : r ∈ p.state.records) {t : Time} (at_ : (r.terminate c now).killAt = some t) :
    t ≤ now + c.killAfter := by
  simp only [WorkerRecord.terminate, Option.some.injEq] at at_
  cases k : r.killAt with
  | none => rw [k] at at_; simp at at_; exact at_ ▸ Int.le_refl _
  | some t' => rw [k] at at_; simp at at_; rw [← at_]; exact h.keptKillAt later r m t' k

theorem Safe.cancel {c : WorkerConfig} {p : HostPlay} (h : Safe c p) {now : Time} (later : p.clock ≤ now)
    (inc : Nat) (id : LaunchId) : Safe c (p.cancel c now inc id) := by
  refine h.quietStep _ _ (quiet_terms _)
    (fun r => if r.incarnation == inc && r.id == id then r.terminate c now else r) (fun r => ?_) ?_ rfl rfl rfl
  · by_cases e : (r.incarnation == inc && r.id == id) = true <;> simp [e, WorkerRecord.terminate]
  · intro r m t at_
    by_cases e : (r.incarnation == inc && r.id == id) = true
    · simp only [e, ↓reduceIte] at at_
      exact terminate_killAt h later m at_
    · simp only [e, Bool.false_eq_true, ↓reduceIte] at at_
      exact h.keptKillAt later r m t at_

theorem Safe.eof {c : WorkerConfig} {p : HostPlay} (h : Safe c p) {now : Time} (later : p.clock ≤ now)
    (inc : Nat) : Safe c (p.eof c now inc) := by
  refine h.quietStep _ _ (quiet_terms _)
    (fun r => if r.incarnation == inc then r.terminate c now else r) (fun r => ?_) ?_ rfl rfl rfl
  · by_cases e : (r.incarnation == inc) = true <;> simp [e, WorkerRecord.terminate]
  · intro r m t at_
    by_cases e : (r.incarnation == inc) = true
    · simp only [e, ↓reduceIte] at at_
      exact terminate_killAt h later m at_
    · simp only [e, Bool.false_eq_true, ↓reduceIte] at at_
      exact h.keptKillAt later r m t at_

theorem bound_mono {a b : Bool} (grows : a = true → b = true) : (if a = true then 1 else 0) ≤ (if b = true then 1 else 0) := by
  cases a <;> cases b <;> simp_all

/-- A launch that starts nothing (asked for before, or refused) keeps what every reachable play
keeps: the group number it took is used by no group. -/
theorem Safe.bump {c : WorkerConfig} {p : HostPlay} (h : Safe c p) {now : Time} (later : p.clock ≤ now)
    (s' : WorkerState) (new : List WorkerEvent) (quiet : ∀ e ∈ new, e.quiet = true)
    (log : s'.log = new ++ p.state.log) (records : s'.records = p.state.records)
    (seen : ∀ x, p.state.seen.contains x = true → s'.seen.contains x = true) :
    Safe c { p with state := s', nextGroup := p.nextGroup + 1, clock := now } where
  aliveBelow := fun g m => Nat.lt_succ_of_lt (h.aliveBelow g m)
  recordsBelow := by
    intro r m
    rw [records] at m
    exact Nat.lt_succ_of_lt (h.recordsBelow r m)
  startedBelow := by
    intro inc id g m
    simp only [log] at m
    exact Nat.lt_succ_of_lt (h.startedBelow inc id g (mem_quiet_append quiet rfl m))
  aliveNodup := h.aliveNodup
  groupsNodup := by simp only [records]; exact h.groupsNodup
  aliveRecorded := by
    intro g m
    simp only [records]
    exact h.aliveRecorded g m
  recordStarted := by
    intro r m
    simp only [records, log] at m ⊢
    exact List.mem_append_right _ (h.recordStarted r m)
  recordSeen := by
    intro r m
    simp only [records] at m
    exact seen _ (h.recordSeen r m)
  endedSeen := by
    intro inc id m
    simp only [log] at m
    exact seen _ (h.endedSeen inc id (mem_quiet_append quiet rfl m))
  groupOnce := by
    intro i1 d1 i2 d2 g m1 m2
    simp only [log] at m1 m2
    exact h.groupOnce i1 d1 i2 d2 g (mem_quiet_append quiet rfl m1) (mem_quiet_append quiet rfl m2)
  startsOnce := by
    intro inc id
    simp only [log]
    rw [launchStarts_quiet_append quiet]
    exact Nat.le_trans (h.startsOnce inc id) (bound_mono (seen _))
  workspacesOnce := by
    intro w
    simp only [records]
    exact h.workspacesOnce w
  killAtBound := by
    intro r m t at_
    simp only [records] at m
    exact h.keptKillAt later r m t at_
  endedDead := by
    intro inc id g ms me
    simp only [log] at ms me
    exact h.endedDead inc id g (mem_quiet_append quiet rfl ms) (mem_quiet_append quiet rfl me)

theorem quiet_refused (inc : Nat) (id : LaunchId) : ∀ e ∈ [WorkerEvent.refused inc id], e.quiet = true := by
  intro e m
  simp only [List.mem_singleton] at m
  rw [m]
  rfl

theorem Safe.launch {c : WorkerConfig} {p : HostPlay} (h : Safe c p) {now : Time} (later : p.clock ≤ now)
    (inc : Nat) (id : LaunchId) (workspace : String) : Safe c (p.launch now inc id workspace) := by
  by_cases dup : p.state.seen.contains (inc, id) = true
  · have e : p.state.launch inc id workspace p.nextGroup = (false, p.state) := by
      unfold WorkerState.launch
      rw [ite_eq_left_of_eq_true _ _ (eq_true dup)]
    simp only [HostPlay.launch, e, Bool.false_eq_true, ↓reduceIte]
    exact h.bump later p.state [] (by simp) rfl rfl (fun _ x => x)
  · by_cases refuse : (inc != p.state.current || p.state.closed.contains inc ||
        p.state.records.any (·.workspace == workspace)) = true
    · have e : p.state.launch inc id workspace p.nextGroup =
          (false, { p.state with seen := (inc, id) :: p.state.seen, log := .refused inc id :: p.state.log }) := by
        unfold WorkerState.launch
        rw [ite_eq_right_of_eq_false _ _ (eq_false dup), ite_eq_left_of_eq_true _ _ (eq_true refuse)]
      simp only [HostPlay.launch, e, Bool.false_eq_true, ↓reduceIte]
      exact h.bump later _ [.refused inc id] (quiet_refused inc id) rfl rfl
        (fun x m => by simp only [List.contains_cons, Bool.or_eq_true]; exact .inr m)
    · have e : p.state.launch inc id workspace p.nextGroup =
          (true, { p.state with
            seen := (inc, id) :: p.state.seen
            records := p.state.records ++ [{ incarnation := inc, id, workspace, group := p.nextGroup }]
            log := .started inc id p.nextGroup :: p.state.log }) := by
        unfold WorkerState.launch
        rw [ite_eq_right_of_eq_false _ _ (eq_false dup), ite_eq_right_of_eq_false _ _ (eq_false refuse)]
      simp only [HostPlay.launch, e, ↓reduceIte]
      simp only [Bool.or_eq_true, bne_iff_ne, ne_eq, not_or, Decidable.not_not, Bool.not_eq_true,
        List.any_eq_false, beq_iff_eq] at refuse
      have fresh : ∀ x, x ∈ p.alive → x ≠ p.nextGroup := fun x m => Nat.ne_of_lt (h.aliveBelow x m)
      have unseen : p.state.seen.contains (inc, id) = false := by simpa using dup
      refine {
        aliveBelow := ?_, recordsBelow := ?_, startedBelow := ?_, aliveNodup := ?_, groupsNodup := ?_,
        aliveRecorded := ?_, recordStarted := ?_, recordSeen := ?_, endedSeen := ?_, groupOnce := ?_,
        startsOnce := ?_, workspacesOnce := ?_, killAtBound := ?_, endedDead := ?_ }
      · intro g m
        simp only [List.mem_cons] at m
        rcases m with rfl | m
        · exact Nat.lt_succ_self _
        · exact Nat.lt_succ_of_lt (h.aliveBelow g m)
      · intro r m
        simp only [List.mem_append, List.mem_singleton] at m
        rcases m with m | rfl
        · exact Nat.lt_succ_of_lt (h.recordsBelow r m)
        · exact Nat.lt_succ_self _
      · intro i d g m
        simp only [List.mem_cons, WorkerEvent.started.injEq] at m
        rcases m with ⟨_, _, rfl⟩ | m
        · exact Nat.lt_succ_self _
        · exact Nat.lt_succ_of_lt (h.startedBelow i d g m)
      · exact List.nodup_cons.mpr ⟨fun m => fresh _ m rfl, h.aliveNodup⟩
      · simp only [List.map_append, List.map_cons, List.map_nil]
        refine List.nodup_append.mpr ⟨h.groupsNodup, by simp, ?_⟩
        intro a am b bm
        simp only [List.mem_singleton] at bm
        obtain ⟨r, rm, rfl⟩ := List.mem_map.mp am
        rw [bm]
        exact Nat.ne_of_lt (h.recordsBelow r rm)
      · intro g m
        simp only [List.mem_cons] at m
        rcases m with rfl | m
        · exact ⟨_, List.mem_append_right _ (List.mem_singleton_self _), rfl⟩
        · obtain ⟨r, rm, rg⟩ := h.aliveRecorded g m
          exact ⟨r, List.mem_append_left _ rm, rg⟩
      · intro r m
        simp only [List.mem_append, List.mem_singleton] at m
        rcases m with m | rfl
        · exact List.mem_cons_of_mem _ (h.recordStarted r m)
        · exact List.mem_cons_self ..
      · intro r m
        simp only [List.mem_append, List.mem_singleton] at m
        rcases m with m | rfl
        · simp only [List.contains_cons, Bool.or_eq_true]; exact .inr (h.recordSeen r m)
        · simp
      · intro i d m
        simp only [List.mem_cons, reduceCtorEq, false_or] at m
        simp only [List.contains_cons, Bool.or_eq_true]
        exact .inr (h.endedSeen i d m)
      · intro i1 d1 i2 d2 g m1 m2
        simp only [List.mem_cons, WorkerEvent.started.injEq] at m1 m2
        rcases m1 with ⟨a1, b1, c1⟩ | m1 <;> rcases m2 with ⟨a2, b2, c2⟩ | m2
        · exact ⟨a1.trans a2.symm, b1.trans b2.symm⟩
        · exact absurd (h.startedBelow _ _ _ m2) (by rw [← c1]; exact Nat.lt_irrefl _)
        · exact absurd (h.startedBelow _ _ _ m1) (by rw [← c2]; exact Nat.lt_irrefl _)
        · exact h.groupOnce i1 d1 i2 d2 g m1 m2
      · intro i d
        unfold launchStarts
        rw [List.countP_cons]
        by_cases same : i = inc ∧ d = id
        · obtain ⟨rfl, rfl⟩ := same
          have zero : launchStarts i d p.state.log = 0 := by
            have := h.startsOnce i d
            rw [unseen] at this
            simpa using this
          unfold launchStarts at zero
          rw [zero]
          simp [WorkerEvent.startOf]
        · have miss : WorkerEvent.startOf i d (.started inc id p.nextGroup) = false := by
            simp only [WorkerEvent.startOf, Bool.and_eq_false_iff, beq_eq_false_iff_ne, ne_eq]
            by_cases a : inc = i
            · exact .inr (fun b => same ⟨a.symm, b.symm⟩)
            · exact .inl a
          rw [miss]
          simp only [Bool.false_eq_true, ↓reduceIte, Nat.add_zero]
          refine Nat.le_trans (h.startsOnce i d) (bound_mono ?_)
          intro m
          simp only [List.contains_cons, Bool.or_eq_true]
          exact .inr m
      · intro w
        rw [List.countP_append]
        by_cases same : workspace = w
        · subst same
          have zero : p.state.records.countP (·.workspace == workspace) = 0 := by
            rw [List.countP_eq_zero]
            intro r m eq
            exact refuse.2 r m (by simpa using eq)
          rw [zero]
          simp
        · have : ([{ incarnation := inc, id, workspace, group := p.nextGroup }] : List WorkerRecord).countP
              (·.workspace == w) = 0 := by simp [same]
          rw [this]
          simpa using h.workspacesOnce w
      · intro r m t at_
        simp only [List.mem_append, List.mem_singleton] at m
        rcases m with m | rfl
        · exact h.keptKillAt later r m t at_
        · simp at at_
      · intro i d g ms me ma
        simp only [List.mem_cons, WorkerEvent.started.injEq, reduceCtorEq, false_or] at ms me ma
        rcases ma with rfl | ma
        · rcases ms with ⟨rfl, rfl, _⟩ | ms
          · have := h.endedSeen i d me
            rw [unseen] at this
            exact absurd this (by decide)
          · exact Nat.lt_irrefl _ (h.startedBelow _ _ _ ms)
        · rcases ms with ⟨_, _, rfl⟩ | ms
          · exact fresh _ ma rfl
          · exact h.endedDead i d g ms me ma

theorem eq_of_countP_le_one {α : Type} {p : α → Bool} {l : List α} (h : l.countP p ≤ 1) {a b : α}
    (ha : a ∈ l) (hb : b ∈ l) (pa : p a = true) (pb : p b = true) : a = b := by
  rw [List.countP_eq_length_filter] at h
  have ma : a ∈ l.filter p := List.mem_filter.mpr ⟨ha, pa⟩
  have mb : b ∈ l.filter p := List.mem_filter.mpr ⟨hb, pb⟩
  generalize l.filter p = f at h ma mb
  match f, h, ma, mb with
  | [x], _, ma, mb =>
    simp only [List.mem_singleton] at ma mb
    rw [ma, mb]
  | [], _, ma, _ => simp at ma
  | _ :: _ :: _, h, _, _ => simp at h

/-- Two starts of one launch in a log whose starts of it are counted once at most start one group. -/
theorem Safe.sameGroup {c : WorkerConfig} {p : HostPlay} (h : Safe c p) {inc : Nat} {id : LaunchId} {g g' : GroupId}
    (m : WorkerEvent.started inc id g ∈ p.state.log) (m' : WorkerEvent.started inc id g' ∈ p.state.log) : g = g' := by
  have bound : launchStarts inc id p.state.log ≤ 1 := by
    have := h.startsOnce inc id
    split at this <;> omega
  have := eq_of_countP_le_one bound m m' (by simp [WorkerEvent.startOf]) (by simp [WorkerEvent.startOf])
  simpa using this

theorem Safe.reap {c : WorkerConfig} {p : HostPlay} (h : Safe c p) {now : Time} (later : p.clock ≤ now)
    (inc : Nat) : Safe c (p.reap now inc) := by
  unfold HostPlay.reap WorkerState.reap
  -- What leaves the file: the records the worker answers for whose group has ended.
  generalize hg : (fun r : WorkerRecord => p.state.owns inc r && !p.readAlive r.group) = gone
  have goneDead : ∀ r, gone r = true → r.group ∉ p.alive := by
    intro r gr ma
    rw [← hg] at gr
    have shown : p.readAlive r.group = true := by simp [readAlive, ma]
    simp [shown] at gr
  have kept : ∀ r ∈ p.state.records, r.group ∈ p.alive → r ∈ p.state.records.filter fun r => !gone r := by
    intro r m ma
    refine List.mem_filter.mpr ⟨m, ?_⟩
    cases gr : gone r
    · rfl
    · exact absurd ma (goneDead r gr)
  have sub : (p.state.records.filter fun r => !gone r).Sublist p.state.records := List.filter_sublist
  have toldEnded : ∀ e ∈ ((p.state.records.filter fun r => gone r && r.incarnation == inc).map fun r =>
      WorkerEvent.ended r.incarnation r.id).reverse,
      ∃ r ∈ p.state.records, gone r = true ∧ e = .ended r.incarnation r.id := by
    intro e m
    simp only [List.mem_reverse, List.mem_map, List.mem_filter, Bool.and_eq_true] at m
    obtain ⟨r, ⟨rm, gr, _⟩, rfl⟩ := m
    exact ⟨r, rm, gr, rfl⟩
  have notStart : ∀ e ∈ ((p.state.records.filter fun r => gone r && r.incarnation == inc).map fun r =>
      WorkerEvent.ended r.incarnation r.id).reverse, ∀ i d g, e ≠ .started i d g := by
    intro e m i d g eq
    obtain ⟨r, _, _, rfl⟩ := toldEnded e m
    cases eq
  refine {
    aliveBelow := fun g m => h.aliveBelow g (settle_alive_sub m)
    recordsBelow := fun r m => h.recordsBelow r (sub.subset m)
    startedBelow := ?_, aliveNodup := settle_alive_nodup _ _ h.aliveNodup
    groupsNodup := h.groupsNodup.sublist (sub.map _)
    aliveRecorded := ?_, recordStarted := ?_
    recordSeen := fun r m => h.recordSeen r (sub.subset m)
    endedSeen := ?_, groupOnce := ?_, startsOnce := ?_
    workspacesOnce := fun w => Nat.le_trans sub.countP_le (h.workspacesOnce w)
    killAtBound := fun r m t at_ => h.keptKillAt later r (sub.subset m) t at_
    endedDead := ?_ }
  · intro i d g m
    simp only [settle, List.mem_append] at m
    rcases m with m | m
    · exact absurd rfl (notStart _ m i d g)
    · exact h.startedBelow i d g m
  · intro g m
    obtain ⟨r, rm, rg⟩ := h.aliveRecorded g (settle_alive_sub m)
    exact ⟨r, kept r rm (rg ▸ settle_alive_sub m), rg⟩
  · intro r m
    exact List.mem_append_right _ (h.recordStarted r (sub.subset m))
  · intro i d m
    simp only [settle, List.mem_append] at m
    rcases m with m | m
    · obtain ⟨r, rm, _, eq⟩ := toldEnded _ m
      simp only [WorkerEvent.ended.injEq] at eq
      rw [eq.1, eq.2]
      exact h.recordSeen r rm
    · exact h.endedSeen i d m
  · intro i1 d1 i2 d2 g m1 m2
    simp only [settle, List.mem_append] at m1 m2
    rcases m1 with m1 | m1
    · exact absurd rfl (notStart _ m1 i1 d1 g)
    rcases m2 with m2 | m2
    · exact absurd rfl (notStart _ m2 i2 d2 g)
    exact h.groupOnce i1 d1 i2 d2 g m1 m2
  · intro i d
    simp only [settle]
    unfold launchStarts
    rw [List.countP_append]
    have : (((p.state.records.filter fun r => gone r && r.incarnation == inc).map fun r =>
        WorkerEvent.ended r.incarnation r.id).reverse).countP (WorkerEvent.startOf i d) = 0 := by
      rw [List.countP_eq_zero]
      intro e m
      obtain ⟨r, _, _, rfl⟩ := toldEnded e m
      simp [WorkerEvent.startOf]
    rw [this, Nat.zero_add]
    exact h.startsOnce i d
  · intro i d g ms me ma
    simp only [settle, List.mem_append] at ms me
    rcases ms with ms | ms
    · exact absurd rfl (notStart _ ms i d g)
    rcases me with me | me
    · obtain ⟨r, rm, gr, eq⟩ := toldEnded _ me
      simp only [WorkerEvent.ended.injEq] at eq
      obtain ⟨rfl, rfl⟩ := eq
      have := h.sameGroup ms (h.recordStarted r rm)
      rw [this] at ma
      exact goneDead r gr (settle_alive_sub ma)
    · exact h.endedDead i d g ms me (settle_alive_sub ma)

theorem Safe.exit {c : WorkerConfig} {p : HostPlay} (h : Safe c p) {now : Time} (later : p.clock ≤ now)
    (g : GroupId) : Safe c (p.exit now g) where
  aliveBelow := fun x m => h.aliveBelow x (List.mem_of_mem_erase m)
  recordsBelow := h.recordsBelow
  startedBelow := h.startedBelow
  aliveNodup := h.aliveNodup.erase g
  groupsNodup := h.groupsNodup
  aliveRecorded := fun x m => h.aliveRecorded x (List.mem_of_mem_erase m)
  recordStarted := h.recordStarted
  recordSeen := h.recordSeen
  endedSeen := h.endedSeen
  groupOnce := h.groupOnce
  startsOnce := h.startsOnce
  workspacesOnce := h.workspacesOnce
  killAtBound := fun r m t at_ => h.keptKillAt later r m t at_
  endedDead := fun i d x ms me ma => h.endedDead i d x ms me (List.mem_of_mem_erase ma)

theorem Safe.step {c : WorkerConfig} {p q : HostPlay} (h : Safe c p) (step : Step c p q) : Safe c q := by
  cases step with
  | start now inc later => exact h.start later inc
  | launch now inc id workspace later => exact h.launch later inc id workspace
  | cancel now inc id later => exact h.cancel later inc id
  | eof now inc later => exact h.eof later inc
  | tick now later => exact h.tick later
  | reap now inc later => exact h.reap later inc
  | exit now g later => exact h.exit later g

theorem Follows.safe {c : WorkerConfig} {p q : HostPlay} (h : Safe c p) (f : Follows c p q) : Safe c q := by
  induction f with
  | refl => exact h
  | step _ step ih => exact ih.step step

theorem Reachable.safe {c : WorkerConfig} {p : HostPlay} (r : Reachable c p) : Safe c p := by
  obtain ⟨clock, f⟩ := r
  exact Follows.safe (Safe.init c clock) f

/-! ## One launch alive in a working directory; a launch once; an `ended` that holds -/

theorem length_le_one_of_eq {α : Type} {l : List α} (nodup : l.Nodup) (same : ∀ a ∈ l, ∀ b ∈ l, a = b) :
    l.length ≤ 1 := by
  match l, nodup, same with
  | [], _, _ => simp
  | [_], _, _ => simp
  | a :: b :: _, nodup, same =>
    have := same a (List.mem_cons_self ..) b (List.mem_cons_of_mem _ (List.mem_cons_self ..))
    simp_all

/-- In each working directory, at most one group the workers started is alive. -/
theorem Reachable.workspace_alone {c : WorkerConfig} {p : HostPlay} (r : Reachable c p) (workspace : String) :
    (p.alive.filter fun g => p.state.records.any fun x => x.group == g && x.workspace == workspace).length ≤ 1 := by
  have h := r.safe
  apply length_le_one_of_eq (h.aliveNodup.filter _)
  intro a am b bm
  simp only [List.mem_filter, List.any_eq_true, Bool.and_eq_true, beq_iff_eq] at am bm
  obtain ⟨_, ra, ram, rag, raw⟩ := am
  obtain ⟨_, rb, rbm, rbg, rbw⟩ := bm
  have same := eq_of_countP_le_one (h.workspacesOnce workspace) ram rbm (by simp [raw]) (by simp [rbw])
  rw [← rag, ← rbg, same]

/-- A worker starts each launch once at most, however often its connection asks. -/
theorem Reachable.started_once {c : WorkerConfig} {p : HostPlay} (r : Reachable c p) (inc : Nat) (id : LaunchId) :
    launchStarts inc id p.state.log ≤ 1 := by
  have := r.safe.startsOnce inc id
  split at this <;> omega

/-- When a worker has told its connection that a launch ended, no process of the launch's group
is alive. -/
theorem Reachable.ended_dead {c : WorkerConfig} {p : HostPlay} (r : Reachable c p) {inc : Nat} {id : LaunchId}
    {g : GroupId} (started : WorkerEvent.started inc id g ∈ p.state.log)
    (ended : WorkerEvent.ended inc id ∈ p.state.log) : g ∉ p.alive :=
  r.safe.endedDead inc id g started ended

theorem mem_killedIn {log : List WorkerEvent} {g : GroupId} (m : WorkerEvent.kill g ∈ log) : g ∈ killedIn log := by
  unfold killedIn
  exact List.mem_filterMap.mpr ⟨_, m, rfl⟩

/-- A worker that starts leaves no group of the run alive. -/
theorem start_none_alive {c : WorkerConfig} {p : HostPlay} (h : Safe c p) (now : Time) (inc : Nat) :
    (p.start now inc).alive = [] := by
  unfold HostPlay.start settle WorkerState.start
  rw [List.filter_eq_nil_iff]
  intro g m
  obtain ⟨r, rm, rfl⟩ := h.aliveRecorded g m
  have hk : r.group ∈ killedIn (((p.state.records.filter fun r => p.readAlive r.group).map fun r =>
      WorkerEvent.kill r.group).reverse ++ p.state.log) := by
    apply mem_killedIn
    apply List.mem_append_left
    simp only [List.mem_reverse, List.mem_map, List.mem_filter]
    exact ⟨r, ⟨rm, by simp [readAlive, m]⟩, rfl⟩
  simp [hk]

/-! ## Nothing a worker started is alive once its connection ended and its kills came -/

/-- What follows the end of worker `inc`'s connection: the worker is closed, and each of its
records has a time to be killed, `T` or before. -/
def Closing (inc : Nat) (T : Time) (p : HostPlay) : Prop :=
  inc ∈ p.state.closed ∧ ∀ r ∈ p.state.records, r.incarnation = inc → ∃ t, r.killAt = some t ∧ t ≤ T

theorem terminate_keeps {c : WorkerConfig} {now T : Time} {r : WorkerRecord}
    (has : ∃ t, r.killAt = some t ∧ t ≤ T) : ∃ t, (r.terminate c now).killAt = some t ∧ t ≤ T := by
  obtain ⟨t, at_, le⟩ := has
  exact ⟨t, by simp [WorkerRecord.terminate, at_], le⟩

theorem eof_closing {c : WorkerConfig} {p : HostPlay} (h : Safe c p) {now : Time} (later : p.clock ≤ now)
    (inc : Nat) : Closing inc (now + c.killAfter) (p.eof c now inc) := by
  refine ⟨by simp [HostPlay.eof, settle, WorkerState.eof], ?_⟩
  intro r m own
  simp only [HostPlay.eof, settle, WorkerState.eof, List.mem_map] at m
  obtain ⟨x, xm, rfl⟩ := m
  by_cases e : (x.incarnation == inc) = true
  · simp only [e, ↓reduceIte]
    cases k : x.killAt with
    | none => exact ⟨now + c.killAfter, by simp [WorkerRecord.terminate, k], Int.le_refl _⟩
    | some t' => exact ⟨t', by simp [WorkerRecord.terminate, k], h.keptKillAt later x xm t' k⟩
  · simp only [e, Bool.false_eq_true, ↓reduceIte] at own
    simp only [beq_iff_eq] at e
    exact absurd own e

/-- What `launch` does to the file: nothing, or a record of the worker that launched, which is
not closed. -/
theorem launch_records (s : WorkerState) (inc : Nat) (id : LaunchId) (workspace : String) (g : GroupId) :
    (s.launch inc id workspace g).2.closed = s.closed ∧
    ((s.launch inc id workspace g).2.records = s.records ∨
      (inc ∉ s.closed ∧ (s.launch inc id workspace g).2.records =
        s.records ++ [{ incarnation := inc, id, workspace, group := g }])) := by
  unfold WorkerState.launch
  split
  · exact ⟨rfl, .inl rfl⟩
  · split
    · exact ⟨rfl, .inl rfl⟩
    · rename_i refuse
      simp only [Bool.or_eq_true, not_or] at refuse
      refine ⟨rfl, .inr ⟨?_, rfl⟩⟩
      intro m
      exact refuse.1.2 (by simpa using m)

theorem Closing.step {c : WorkerConfig} {p q : HostPlay} {inc : Nat} {T : Time} (cl : Closing inc T p)
    (step : Step c p q) : Closing inc T q := by
  obtain ⟨closed, killed⟩ := cl
  cases step with
  | start now i _ => exact ⟨by simpa [HostPlay.start, settle, WorkerState.start] using closed,
      by simpa [HostPlay.start, settle, WorkerState.start] using killed⟩
  | tick now _ => exact ⟨by simpa [HostPlay.tick, settle, WorkerState.tick] using closed,
      by simpa [HostPlay.tick, settle, WorkerState.tick] using killed⟩
  | exit now g _ => exact ⟨closed, killed⟩
  | launch now i id workspace _ =>
    obtain ⟨sameClosed, rec⟩ := launch_records p.state i id workspace p.nextGroup
    refine ⟨by simp only [HostPlay.launch]; rw [sameClosed]; exact closed, ?_⟩
    intro r m own
    simp only [HostPlay.launch] at m
    rcases rec with same | ⟨fresh, grown⟩
    · rw [same] at m; exact killed r m own
    · rw [grown] at m
      simp only [List.mem_append, List.mem_singleton] at m
      rcases m with m | rfl
      · exact killed r m own
      · simp only at own; rw [own] at fresh; exact absurd closed fresh
  | cancel now i id _ =>
    refine ⟨by simpa [HostPlay.cancel, settle, WorkerState.cancel] using closed, ?_⟩
    intro r m own
    simp only [HostPlay.cancel, settle, WorkerState.cancel, List.mem_map] at m
    obtain ⟨x, xm, rfl⟩ := m
    by_cases e : (x.incarnation == i && x.id == id) = true
    · simp only [e, ↓reduceIte] at own ⊢
      exact terminate_keeps (killed x xm own)
    · simp only [e, Bool.false_eq_true, ↓reduceIte] at own ⊢
      exact killed x xm own
  | eof now i _ =>
    refine ⟨by simp [HostPlay.eof, settle, WorkerState.eof, closed], ?_⟩
    intro r m own
    simp only [HostPlay.eof, settle, WorkerState.eof, List.mem_map] at m
    obtain ⟨x, xm, rfl⟩ := m
    by_cases e : (x.incarnation == i) = true
    · simp only [e, ↓reduceIte] at own ⊢
      exact terminate_keeps (killed x xm own)
    · simp only [e, Bool.false_eq_true, ↓reduceIte] at own ⊢
      exact killed x xm own
  | reap now i _ =>
    refine ⟨by simpa [HostPlay.reap, settle, WorkerState.reap] using closed, ?_⟩
    intro r m own
    simp only [HostPlay.reap, settle, WorkerState.reap, List.mem_filter] at m
    exact killed r m.1 own

theorem Closing.follows {c : WorkerConfig} {p q : HostPlay} {inc : Nat} {T : Time} (cl : Closing inc T p)
    (f : Follows c p q) : Closing inc T q := by
  induction f with
  | refl => exact cl
  | step _ step ih => exact ih.step step

/-- A tick at `T` or later kills every group of a closing worker that is alive. -/
theorem tick_kills_closing {c : WorkerConfig} {q : HostPlay} {inc : Nat} {T t1 : Time} (h : Safe c q)
    (cl : Closing inc T q) (waited : T ≤ t1) :
    ∀ id g, WorkerEvent.started inc id g ∈ q.state.log → g ∉ (q.tick t1).alive := by
  intro id g ms ma
  have alive := settle_alive_sub ma
  obtain ⟨r, rm, rfl⟩ := h.aliveRecorded _ alive
  have same := h.groupOnce _ _ _ _ _ (h.recordStarted r rm) ms
  obtain ⟨t, at_, le⟩ := cl.2 r rm same.1
  have hk : r.group ∈ killedIn (q.state.tick t1 q.readAlive).log := by
    apply mem_killedIn
    simp only [WorkerState.tick]
    apply List.mem_append_left
    simp only [List.mem_reverse, List.mem_map, List.mem_filter, Bool.and_eq_true]
    refine ⟨r, ⟨rm, ?_, by simp [readAlive, alive]⟩, rfl⟩
    simp only [WorkerRecord.due, at_, decide_eq_true_eq]
    exact Int.le_trans le waited
  simp only [HostPlay.tick, settle, List.mem_filter] at ma
  simp [hk] at ma

/-- A group that has ended stays ended: a group the operating system starts has a new number. -/
theorem Step.keepsDead {c : WorkerConfig} {p q : HostPlay} (step : Step c p q) {g : GroupId}
    (below : g < p.nextGroup) (dead : g ∉ p.alive) : g < q.nextGroup ∧ g ∉ q.alive := by
  cases step with
  | start now inc _ => exact ⟨below, fun m => dead (settle_alive_sub m)⟩
  | tick now _ => exact ⟨below, fun m => dead (settle_alive_sub m)⟩
  | cancel now inc id _ => exact ⟨below, fun m => dead (settle_alive_sub m)⟩
  | eof now inc _ => exact ⟨below, fun m => dead (settle_alive_sub m)⟩
  | reap now inc _ => exact ⟨below, fun m => dead (settle_alive_sub m)⟩
  | exit now x _ => exact ⟨below, fun m => dead (List.mem_of_mem_erase m)⟩
  | launch now inc id workspace _ =>
    refine ⟨Nat.lt_succ_of_lt below, fun m => ?_⟩
    simp only [HostPlay.launch] at m
    split at m
    · simp only [List.mem_cons] at m
      rcases m with rfl | m
      · exact Nat.lt_irrefl _ below
      · exact dead m
    · exact dead m

theorem Follows.keepsDead {c : WorkerConfig} {p q : HostPlay} (f : Follows c p q) {g : GroupId}
    (below : g < p.nextGroup) (dead : g ∉ p.alive) : g < q.nextGroup ∧ g ∉ q.alive := by
  induction f with
  | refl => exact ⟨below, dead⟩
  | step _ step ih => exact step.keepsDead ih.1 ih.2

/-- A closed worker starts nothing: every start of it a later log shows, the log showed before. -/
theorem Follows.no_new_starts {c : WorkerConfig} {p q : HostPlay} {inc : Nat} (closed : inc ∈ p.state.closed)
    (f : Follows c p q) :
    inc ∈ q.state.closed ∧ ∀ id g, WorkerEvent.started inc id g ∈ q.state.log → WorkerEvent.started inc id g ∈ p.state.log := by
  induction f with
  | refl => exact ⟨closed, fun _ _ m => m⟩
  | step _ step ih =>
    obtain ⟨cl, back⟩ := ih
    have quietBack : ∀ {q : HostPlay} {s : WorkerState} {now : Time} (new : List WorkerEvent),
        (∀ e ∈ new, e.quiet = true) → s.log = new ++ q.state.log →
        ∀ id g, WorkerEvent.started inc id g ∈ (q.settle now s).state.log → WorkerEvent.started inc id g ∈ q.state.log := by
      intro q s now new quiet log id g m
      simp only [settle, log] at m
      exact mem_quiet_append quiet rfl m
    cases step with
    | start now i _ =>
      exact ⟨by simpa [HostPlay.start, settle, WorkerState.start] using cl,
        fun id g m => back id g (quietBack _ (quiet_kills _) rfl id g m)⟩
    | tick now _ =>
      exact ⟨by simpa [HostPlay.tick, settle, WorkerState.tick] using cl,
        fun id g m => back id g (quietBack _ (quiet_kills _) rfl id g m)⟩
    | cancel now i id _ =>
      exact ⟨by simpa [HostPlay.cancel, settle, WorkerState.cancel] using cl,
        fun id' g m => back id' g (quietBack _ (quiet_terms _) rfl id' g m)⟩
    | eof now i _ =>
      exact ⟨by simp [HostPlay.eof, settle, WorkerState.eof, cl],
        fun id g m => back id g (quietBack _ (quiet_terms _) rfl id g m)⟩
    | exit now x _ => exact ⟨cl, back⟩
    | reap now i _ =>
      refine ⟨by simpa [HostPlay.reap, settle, WorkerState.reap] using cl, fun id g m => back id g ?_⟩
      simp only [HostPlay.reap, settle, WorkerState.reap, List.mem_append] at m
      rcases m with m | m
      · simp only [List.mem_reverse, List.mem_map] at m
        obtain ⟨_, _, eq⟩ := m
        cases eq
      · exact m
    | launch now i id workspace _ =>
      obtain ⟨sameClosed, _⟩ := launch_records _ i id workspace _
      refine ⟨by simp only [HostPlay.launch]; rw [sameClosed]; exact cl, fun id' g m => back id' g ?_⟩
      simp only [HostPlay.launch] at m
      unfold WorkerState.launch at m
      split at m
      · exact m
      · split at m
        · simp only [List.mem_cons, reduceCtorEq, false_or] at m
          exact m
        · rename_i refuse
          simp only [List.mem_cons, WorkerEvent.started.injEq] at m
          rcases m with ⟨rfl, _, _⟩ | m
          · simp only [Bool.or_eq_true, not_or] at refuse
            exact absurd (by simpa using cl) refuse.1.2
          · exact m

/-- Once a worker's connection has ended at `t0`, a tick at `t0 + killAfter` or later leaves no
group the worker started alive, then or later, whatever happens before and after it. -/
theorem Reachable.eof_none_alive {c : WorkerConfig} {p : HostPlay} (r : Reachable c p) {t0 : Time}
    (late0 : p.clock ≤ t0) (inc : Nat) {q : HostPlay} (between : Follows c (p.eof c t0 inc) q) {t1 : Time}
    (waited : t0 + c.killAfter ≤ t1) {z : HostPlay} (after : Follows c (q.tick t1) z) :
    ∀ id g, WorkerEvent.started inc id g ∈ z.state.log → g ∉ z.alive := by
  intro id g mz
  have rq : Reachable c q := (r.follows (.step .refl (.eof t0 inc late0))).follows between
  have hq := rq.safe
  have cl : Closing inc (t0 + c.killAfter) q := (eof_closing r.safe late0 inc).follows between
  have closedT : inc ∈ (q.tick t1).state.closed := by
    simpa [HostPlay.tick, settle, WorkerState.tick] using cl.1
  have mT := (after.no_new_starts closedT).2 id g mz
  have mq : WorkerEvent.started inc id g ∈ q.state.log := by
    simp only [HostPlay.tick, settle, WorkerState.tick] at mT
    exact mem_quiet_append (quiet_kills _) rfl mT
  have deadT := tick_kills_closing hq cl waited id g mq
  have belowT : g < (q.tick t1).nextGroup := hq.startedBelow inc id g mq
  exact (after.keepsDead belowT deadT).2

/-- info: 'Contraagent.HostPlay.Reachable.eof_none_alive' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.eof_none_alive

end HostPlay

end Contraagent
