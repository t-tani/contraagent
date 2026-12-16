import Contraagent.Remote.Worker.Host
import Contraagent.Remote.Confine.Descendants

/-!
# A confined launch cannot reach its worker

C12. `Worker/Host.lean` proves its theorems while the coding agent cannot reach the worker: it
cannot change or remove the file of records, stop the worker's process, or end a group but
its own, and `HostPlay.Step` has no step of the agent's. Here the agent of every launch acts on
the worker's host (`ConfinedStep.agent`: it writes a file, signals a group or stops the
worker), and so may a process outside at its request (`ConfinedStep.outside`). That the agent
cannot reach the worker is then a theorem: when every launch of the worker is confined by the
plan `prepare` made for it, each step of an agent is no step or an end of its own group, which
`HostPlay` has already (`ConfinedStep.within`). So every play a confined worker reaches is one
`HostPlay` reaches (`ConfinedReachable.host`), and each theorem of `Worker/Host.lean` holds of
it with no assumption on the agent (`ConfinedReachable.workspace_alone`, `.started_once`,
`.ended_dead`, `.eof_none_alive`, `confined_start_none_alive`). The group of a confined launch
is its PID namespace, so a process that leaves its session (`setsid`) stays in it.

The theorems take, of each group `g` of the worker: the input of its launch (`inputs g`), its
plan (`plans g`), the mounts bubblewrap made (`made g`) and the mechanisms in force for its
child (`child g`); and:

* `h1` (H1): the kernel enforces each launch's plan and passes it on: a process of the launch
  makes an act only when a restriction descending from the launch's first process permits it.
* `h2` (H2): what the canary measured is in force for each launch's child.
* `h3` (H3): no process outside the confinement acts for a launch.
* `h5` (H5): bubblewrap made each launch's mounts as the plan gives them.
* `h6` (H6): the worker runs as installed: it started each launch with the plan `prepare` made
  from its hello, which hides the file of records, and it started no launch without one (the
  check refuses a worker that runs a kind with a confinement and one without).
-/

namespace Contraagent

/-- What a process of a launch can do to the worker's host, of what the worker's records and
groups are: write a path (when the path is the file of records or above it, the file then holds
`records`), signal a group (its processes end), or stop the worker's process. -/
inductive AgentAct where
  | write (path : HostPath) (records : List WorkerRecord)
  | signal (group : GroupId)
  | stopWorker
  deriving Repr

/-- What an act does to a play, the file of records at `recordsFile`. A stopped worker takes no
step after, which a play allows: the play holds nothing else of it. -/
def HostPlay.act (recordsFile : HostPath) (p : HostPlay) : AgentAct → HostPlay
  | .write path records =>
    if pathsApart path recordsFile then p else { p with state := { p.state with records := records } }
  | .signal g => { p with alive := p.alive.erase g }
  | .stopWorker => p

/-- Whether a restriction lets a process of group `own` make an act: a write that lands on the
worker's host where it may write; a signal to its own group only, and no stop of the worker,
when its PID namespace is its launch's own. -/
def Restriction.permits (r : Restriction) (own : GroupId) : AgentAct → Bool
  | .write path _ => r.allows ⟨path, true⟩ && reachesHost r.binds path
  | .signal g => g == own || !r.pid
  | .stopWorker => !r.pid

/-- H1, of the acts on the worker's host: when every mechanism is in force for a launch's child,
a process of its group makes an act only when a restriction that descends from the launch's
first process permits it. -/
def KernelEnforcesActs (child : GroupId → List Mechanism) (kernel : GroupId → AgentAct → Bool)
    (root : GroupId → Restriction) : Prop :=
  ∀ g, (∀ m, m ∈ child g) → ∀ act, kernel g act = true → ∃ r, Descends (root g) r ∧ r.permits g act = true

/-- One step beside a worker's host: a method of a worker or a group's end (`HostPlay.Step`), an
act of a process of a live group that the kernel lets it make (`kernel`), or an act that a
process outside makes at its request (`relays`). -/
inductive ConfinedStep (c : WorkerConfig) (recordsFile : HostPath) (kernel relays : GroupId → AgentAct → Bool)
    (p : HostPlay) : HostPlay → Prop
  | worker {q : HostPlay} : HostPlay.Step c p q → ConfinedStep c recordsFile kernel relays p q
  | agent (g : GroupId) (act : AgentAct) :
      g ∈ p.alive → kernel g act = true → ConfinedStep c recordsFile kernel relays p (p.act recordsFile act)
  | outside (g : GroupId) (act : AgentAct) :
      g ∈ p.alive → relays g act = true → ConfinedStep c recordsFile kernel relays p (p.act recordsFile act)

/-- The plays that follow `p`. -/
inductive ConfinedFollows (c : WorkerConfig) (recordsFile : HostPath) (kernel relays : GroupId → AgentAct → Bool)
    (p : HostPlay) : HostPlay → Prop
  | refl : ConfinedFollows c recordsFile kernel relays p p
  | step {q r : HostPlay} : ConfinedFollows c recordsFile kernel relays p q →
      ConfinedStep c recordsFile kernel relays q r → ConfinedFollows c recordsFile kernel relays p r

/-- The plays that follow a host where no worker of the run has started. -/
def ConfinedReachable (c : WorkerConfig) (recordsFile : HostPath) (kernel relays : GroupId → AgentAct → Bool)
    (p : HostPlay) : Prop :=
  ∃ clock : Time, ConfinedFollows c recordsFile kernel relays { clock := clock } p

section

variable {c : WorkerConfig} {recordsFile : HostPath} {kernel relays : GroupId → AgentAct → Bool} {hello : Hello}
  {inputs : GroupId → ConfineInput} {plans : GroupId → Plan} {made : GroupId → List Bind}
  {child : GroupId → List Mechanism}
  (h1 : KernelEnforcesActs child kernel fun g => (plans g).root (made g))
  (h2 : ∀ g, MeasuredAsSeen hello (child g))
  (h3 : ∀ g, NoOutsideActs (relays g))
  (h5 : ∀ g, BwrapMounts (plans g) (made g))
  (h6 : ∀ g, prepare hello (inputs g) = .ok (plans g) ∧ recordsFile ∈ (inputs g).hidden)

include h1 h2 h5 h6 in
/-- What a process of a confined launch may do to the worker's host: no write over the file of
records, no signal but to its own group, and no stop of the worker. -/
theorem agent_apart {g : GroupId} {act : AgentAct} (k : kernel g act = true) :
    (∀ path records, act = .write path records → pathsApart path recordsFile = true) ∧
      (∀ g', act = .signal g' → g' = g) ∧ act ≠ .stopWorker := by
  obtain ⟨prepared, hid⟩ := h6 g
  have compiled := (prepare_ok prepared).2
  have all : ∀ m, m ∈ child g := fun m => h2 g m ((compile_ok_sound compiled).1 m)
  obtain ⟨r, d, permits⟩ := h1 g all act k
  obtain ⟨binds, _, pid, _⟩ := d.allows
  obtain ⟨apart, _, pidns, _⟩ := Plan.apart_worker compiled hid
  have rpid : r.pid = true := by
    rw [pid]
    simp only [Plan.root]
    exact List.contains_iff_mem.mpr pidns
  refine ⟨fun path records e => ?_, fun g' e => ?_, fun e => ?_⟩
  · subst e
    simp only [Restriction.permits, Bool.and_eq_true] at permits
    have lands := permits.2
    rw [binds] at lands
    simp only [Plan.root] at lands
    rw [h5 g] at lands
    unfold reachesHost at lands
    split at lands
    · rename_i b v
      obtain ⟨mem, cov⟩ := view_mem v
      exact apart_below (apart b mem (by simpa using lands)) cov
    · cases lands
  · subst e
    simpa [Restriction.permits, rpid] using permits
  · subst e
    simp [Restriction.permits, rpid] at permits

include h1 h2 h3 h5 h6 in
/-- Each step beside a confined worker is no step, or a step `HostPlay` has: an act of an agent
writes nothing over the file of records and ends no group but its own. -/
theorem ConfinedStep.within {p q : HostPlay} (step : ConfinedStep c recordsFile kernel relays p q) :
    q = p ∨ HostPlay.Step c p q := by
  cases step with
  | worker s => exact .inr s
  | outside g act _ r => rw [h3 g act] at r; cases r
  | agent g act _ k =>
    obtain ⟨writes, signals, stops⟩ := agent_apart h1 h2 h5 h6 k
    cases act with
    | write path records =>
      exact .inl (by simp [HostPlay.act, writes path records rfl])
    | signal g' =>
      cases signals g' rfl
      exact .inr (.exit p.clock g (Int.le_refl _))
    | stopWorker => exact absurd rfl stops

include h1 h2 h3 h5 h6 in
/-- Every play that follows beside a confined worker follows beside its host's system alone. -/
theorem ConfinedFollows.host {p q : HostPlay} (f : ConfinedFollows c recordsFile kernel relays p q) :
    HostPlay.Follows c p q := by
  induction f with
  | refl => exact .refl
  | step _ s ih =>
    rcases ConfinedStep.within h1 h2 h3 h5 h6 s with e | s'
    · exact e ▸ ih
    · exact .step ih s'

include h1 h2 h3 h5 h6 in
/-- C12: every play a confined worker reaches, its agents acting as their plans let them, is one
that `HostPlay` reaches, where the agent cannot reach the worker. -/
theorem ConfinedReachable.host {p : HostPlay} (r : ConfinedReachable c recordsFile kernel relays p) :
    HostPlay.Reachable c p := by
  obtain ⟨clock, f⟩ := r
  exact ⟨clock, ConfinedFollows.host h1 h2 h3 h5 h6 f⟩

include h1 h2 h3 h5 h6 in
/-- `Reachable.workspace_alone`, with the agents acting: in each working directory, at most one
group the workers started is alive. -/
theorem ConfinedReachable.workspace_alone {p : HostPlay} (r : ConfinedReachable c recordsFile kernel relays p)
    (workspace : String) :
    (p.alive.filter fun g => p.state.records.any fun x => x.group == g && x.workspace == workspace).length ≤ 1 :=
  (ConfinedReachable.host h1 h2 h3 h5 h6 r).workspace_alone workspace

include h1 h2 h3 h5 h6 in
/-- `Reachable.started_once`, with the agents acting. -/
theorem ConfinedReachable.started_once {p : HostPlay} (r : ConfinedReachable c recordsFile kernel relays p)
    (inc : Nat) (id : LaunchId) : startsOf inc id p.state.log ≤ 1 :=
  (ConfinedReachable.host h1 h2 h3 h5 h6 r).started_once inc id

include h1 h2 h3 h5 h6 in
/-- `Reachable.ended_dead`, with the agents acting. -/
theorem ConfinedReachable.ended_dead {p : HostPlay} (r : ConfinedReachable c recordsFile kernel relays p)
    {inc : Nat} {id : LaunchId} {g : GroupId} (started : WorkerEvent.started inc id g ∈ p.state.log)
    (ended : WorkerEvent.ended inc id ∈ p.state.log) : g ∉ p.alive :=
  (ConfinedReachable.host h1 h2 h3 h5 h6 r).ended_dead started ended

include h1 h2 h3 h5 h6 in
/-- `start_none_alive`, with the agents acting. -/
theorem confined_start_none_alive {p : HostPlay} (r : ConfinedReachable c recordsFile kernel relays p) (now : Time)
    (inc : Nat) : (p.start now inc).alive = [] :=
  HostPlay.start_none_alive (ConfinedReachable.host h1 h2 h3 h5 h6 r).safe now inc

include h1 h2 h3 h5 h6 in
/-- `Reachable.eof_none_alive`, with the agents acting: once a worker's connection ended, a tick
`killAfter` later or more leaves no group it started alive, then or later. -/
theorem ConfinedReachable.eof_none_alive {p : HostPlay} (r : ConfinedReachable c recordsFile kernel relays p)
    {t0 : Time} (late0 : p.clock ≤ t0) (inc : Nat) {q : HostPlay}
    (between : ConfinedFollows c recordsFile kernel relays (p.eof c t0 inc) q) {t1 : Time}
    (waited : t0 + c.killAfter ≤ t1) {z : HostPlay} (after : ConfinedFollows c recordsFile kernel relays (q.tick t1) z) :
    ∀ id g, WorkerEvent.started inc id g ∈ z.state.log → g ∉ z.alive :=
  (ConfinedReachable.host h1 h2 h3 h5 h6 r).eof_none_alive late0 inc (ConfinedFollows.host h1 h2 h3 h5 h6 between)
    waited (ConfinedFollows.host h1 h2 h3 h5 h6 after)

end

/-- info: 'Contraagent.ConfinedReachable.host' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms ConfinedReachable.host

end Contraagent
