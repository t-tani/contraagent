import Contraagent.Execution.Services

/-!
# A service runs once at a time, and the run's end stops it

Of the description of `Services`: in every state a run reaches, the log shows, for each claim
name, as many stops as starts that went well, and one start more exactly while its service is
up (`Reachable.one_at_a_time`), so a service is started again, by a restart, only after its
stop; once the run's end closed the services, a task starts none (`hold_closed`); and the run's
end leaves no service up (`close_none_up`), each start that went well, a restart's too, with its
stop (`Reachable.close_stops_each`).
-/

namespace Contraagent

/-- Whether an event is a start of `name` that went well. -/
def ServiceEvent.startedWell (name : String) : ServiceEvent → Bool
  | .start started _ _ none => started == name
  | _ => false

/-- Whether an event is a stop of `name`. -/
def ServiceEvent.stoppedOf (name : String) : ServiceEvent → Bool
  | .stop stopped _ _ => stopped == name
  | _ => false

/-- How many starts of `name` that went well a log shows. -/
def startsOf (name : String) (log : List ServiceEvent) : Nat :=
  log.countP (ServiceEvent.startedWell name)

/-- How many stops of `name` a log shows. -/
def stopsOf (name : String) (log : List ServiceEvent) : Nat :=
  log.countP (ServiceEvent.stoppedOf name)

namespace ServicesState

theorem lookup_filter_ne (states : List (String × ServiceState)) (name other : String)
    (differs : other ≠ name) : (states.filter (·.1 != name)).lookup other = states.lookup other := by
  induction states with
  | nil => rfl
  | cons entry rest ih =>
    obtain ⟨key, state⟩ := entry
    by_cases same : key = name
    · subst same
      have miss : (other == key) = false := by simpa using differs
      simp [List.lookup_cons, miss, ih]
    · have keep : (key != name) = true := by simpa using same
      simp only [List.filter_cons, keep, ↓reduceIte, List.lookup_cons]
      rw [ih]

theorem stateOf_setState_self (s : ServicesState) (name : String) (state : ServiceState) :
    (s.setState name state).stateOf name = state := by
  simp [stateOf, setState]

theorem stateOf_setState_other (s : ServicesState) (name other : String) (state : ServiceState)
    (differs : other ≠ name) : (s.setState name state).stateOf other = s.stateOf other := by
  have miss : (other == name) = false := by simpa using differs
  simp [stateOf, setState, List.lookup_cons, miss, lookup_filter_ne _ _ _ differs]

theorem stateOf_congr {s s' : ServicesState} (same : s'.states = s.states) (name : String) :
    s'.stateOf name = s.stateOf name := by
  unfold stateOf
  rw [same]

/-- What every reachable state keeps: of each name, the log shows as many stops as starts that
went well, and one start more exactly while its service is up. -/
def Once (s : ServicesState) : Prop :=
  ∀ name, startsOf name s.log = stopsOf name s.log + if (s.stateOf name).up then 1 else 0

theorem Once.congr {s s' : ServicesState} (h : Once s) (log : s'.log = s.log)
    (up : ∀ name, (s'.stateOf name).up = (s.stateOf name).up) : Once s' := by
  intro name
  rw [log, up name]
  exact h name

/-- Changing what a name's service holds, but whether it is up, keeps it. -/
theorem Once.setState {s : ServicesState} (h : Once s) (name : String) (state : ServiceState)
    (up : state.up = (s.stateOf name).up) : Once (s.setState name state) := by
  refine Once.congr (s' := s.setState name state) h rfl ?_
  intro other
  by_cases same : other = name
  · rw [same, stateOf_setState_self, up]
  · rw [stateOf_setState_other _ _ _ _ same]

/-- Writing a line that is a start that did not go well keeps it. -/
theorem Once.wrote {s s' : ServicesState} (h : Once s) (name key : String) (error : String)
    (log : s'.log = .start name key none (some error) :: s.log)
    (up : ∀ name, (s'.stateOf name).up = (s.stateOf name).up) : Once s' := by
  intro other
  rw [log, up other]
  simpa [startsOf, stopsOf, List.countP_cons, ServiceEvent.startedWell, ServiceEvent.stoppedOf] using h other

/-- A service that was not up starts well: it keeps it. -/
theorem Once.started {s s' : ServicesState} (h : Once s) (name key : String) (address : Option String)
    (log : s'.log = .start name key address none :: s.log)
    (down : (s.stateOf name).up = false) (up : (s'.stateOf name).up = true)
    (others : ∀ other, other ≠ name → (s'.stateOf other).up = (s.stateOf other).up) : Once s' := by
  intro other
  rw [log]
  by_cases hit : other = name
  · have was := h name
    rw [down] at was
    rw [hit, up]
    simp only [startsOf, stopsOf, List.countP_cons, ServiceEvent.startedWell, ServiceEvent.stoppedOf,
      beq_self_eq_true] at was ⊢
    simp at was ⊢
    omega
  · have miss : (name == other) = false := by simpa using fun eq : name = other => hit eq.symm
    rw [others other hit]
    simpa [startsOf, stopsOf, List.countP_cons, ServiceEvent.startedWell, ServiceEvent.stoppedOf, miss] using h other

/-- A service that was up stops: it keeps it. -/
theorem Once.stopped {s s' : ServicesState} (h : Once s) (name : String) (cause : ServiceStopCause)
    (error : Option String) (log : s'.log = .stop name cause error :: s.log)
    (wasUp : (s.stateOf name).up = true) (down : (s'.stateOf name).up = false)
    (others : ∀ other, other ≠ name → (s'.stateOf other).up = (s.stateOf other).up) : Once s' := by
  intro other
  rw [log]
  by_cases hit : other = name
  · have was := h name
    rw [wasUp] at was
    rw [hit, down]
    simp only [startsOf, stopsOf, List.countP_cons, ServiceEvent.startedWell, ServiceEvent.stoppedOf,
      beq_self_eq_true] at was ⊢
    simp at was ⊢
    omega
  · have miss : (name == other) = false := by simpa using fun eq : name = other => hit eq.symm
    rw [others other hit]
    simpa [startsOf, stopsOf, List.countP_cons, ServiceEvent.startedWell, ServiceEvent.stoppedOf, miss] using h other

end ServicesState

open ServicesState

namespace ServicesConfig

theorem start_once {s : ServicesState} (h : Once s) (name : String) (key : Key) (state : ServiceState)
    (answer : StartAnswer) (down : (s.stateOf name).up = false) (same : state.up = false) :
    Once (start s name key state answer).1 := by
  cases answer with
  | raised error failedAt =>
    refine Once.wrote (h.setState name { state with failed := some error, failedAt := failedAt }
      (by rw [down]; exact same)) name key error rfl ?_
    intro other
    rfl
  | gave address =>
    refine Once.started h name key address rfl down ?_ ?_
    · exact congrArg ServiceState.up (stateOf_setState_self s name _)
    · intro other differs
      exact congrArg ServiceState.up (stateOf_setState_other s name other _ differs)

theorem acquire_once (cfg : ServicesConfig) {s : ServicesState} (h : Once s) (name : String) (key : Key)
    (outside : ServiceOutside) : Once (cfg.acquire s name key outside).1 := by
  unfold acquire
  dsimp only
  split
  · exact h
  · have cleared := h.setState name { s.stateOf name with failed := none } rfl
    split
    · exact cleared
    · split
      · exact cleared
      · rename_i down
        simp at down
        apply start_once cleared
        · rw [stateOf_setState_self]; exact down
        · exact down

theorem acquireAll_once (cfg : ServicesConfig) (key : Key) (outside : String → ServiceOutside)
    (names : List String) : ∀ (s : ServicesState) (held : List (String × Option String)), Once s →
      Once (cfg.acquireAll key outside s names held).1 := by
  induction names with
  | nil => intro s held h; exact h
  | cons name rest ih =>
    intro s held h
    unfold acquireAll
    have one := cfg.acquire_once h name key (outside name)
    split
    · rename_i s' failure eq
      rw [eq] at one
      exact one
    · rename_i s' address eq
      rw [eq] at one
      exact ih s' _ one

theorem hold_once (cfg : ServicesConfig) (env : ServicesEnv) {s : ServicesState} (h : Once s)
    (task : Task) (outside : String → ServiceOutside) : Once (cfg.hold env s task outside).1 := by
  unfold hold
  dsimp only
  split
  · exact h
  · split
    · exact h
    · exact cfg.acquireAll_once task.key outside _ s [] h

/-- A service whose start raised rests: until the cool-off has passed since, and for the
whole run with no cool-off, a task that claims the name fails with what the start raised,
and nothing else happens. -/
theorem acquire_resting (cfg : ServicesConfig) (s : ServicesState) (name : String) (key : Key)
    (outside : ServiceOutside) (error : String) (failed : (s.stateOf name).failed = some error)
    (within : ∀ cooloff, cfg.cooloffS = some cooloff → outside.now - (s.stateOf name).failedAt < cooloff) :
    cfg.acquire s name key outside = (s, .error (.notStarted name error)) := by
  have rests : cfg.resting outside.now (s.stateOf name) = true := by
    unfold resting
    rw [failed]
    cases cooloff : cfg.cooloffS with
    | none => rfl
    | some length => simpa using within length cooloff
  simp [acquire, rests, failed]

/-- A start that raised leaves the service resting with what it raised and when. -/
theorem start_raised (s : ServicesState) (name : String) (key : Key) (state : ServiceState)
    (error : String) (failedAt : Time) :
    ((start s name key state (.raised error failedAt)).1.stateOf name).failed = some error ∧
      ((start s name key state (.raised error failedAt)).1.stateOf name).failedAt = failedAt :=
  ⟨congrArg ServiceState.failed (stateOf_setState_self s name _),
    congrArg ServiceState.failedAt (stateOf_setState_self s name _)⟩

/-- Once the run's end closed the services, acquiring a name fails and starts nothing. -/
theorem acquire_closed (cfg : ServicesConfig) (s : ServicesState) (name : String) (key : Key)
    (outside : ServiceOutside) (closed : s.closed = true) :
    (cfg.acquire s name key outside).1.log = s.log ∧ (cfg.acquire s name key outside).1.closed = true ∧
      ∃ failure, (cfg.acquire s name key outside).2 = .error failure := by
  unfold acquire
  dsimp only
  split
  · exact ⟨rfl, closed, _, rfl⟩
  · have still : (s.setState name { s.stateOf name with failed := none }).closed = true := closed
    simp only [still, Bool.true_or, ↓reduceIte]
    exact ⟨rfl, trivial, _, rfl⟩

/-- Once the run's end closed the services, a task starts none: nothing is written to
`services.jsonl`, and the services stay closed. -/
theorem hold_closed (cfg : ServicesConfig) (env : ServicesEnv) (s : ServicesState) (task : Task)
    (outside : String → ServiceOutside) (closed : s.closed = true) :
    (cfg.hold env s task outside).1.log = s.log ∧ (cfg.hold env s task outside).1.closed = true := by
  unfold hold
  dsimp only
  split
  · exact ⟨rfl, closed⟩
  · split
    · exact ⟨rfl, closed⟩
    · cases env.names task with
      | nil => exact ⟨rfl, closed⟩
      | cons name rest =>
        unfold acquireAll
        obtain ⟨log, still, failure, failed⟩ := cfg.acquire_closed s name task.key (outside name) closed
        split
        · rename_i s' _ eq
          rw [eq] at log still
          exact ⟨log, still⟩
        · rename_i s' _ eq
          rw [eq] at failed
          cases failed

end ServicesConfig

namespace ServicesState

theorem stopOne_closed (cause : ServiceStopCause) (stop : String → Option String) (s : ServicesState)
    (name : String) : (stopOne cause stop s name).closed = s.closed := by
  unfold stopOne
  dsimp only
  split <;> rfl

theorem stopOne_starts (cause : ServiceStopCause) (stop : String → Option String) (s : ServicesState)
    (name other : String) : startsOf other (stopOne cause stop s name).log = startsOf other s.log := by
  unfold stopOne
  dsimp only
  split
  · simp [startsOf, ServiceEvent.startedWell]
  · rfl

/-- Stopping a service starts none. -/
theorem stopOne_down (cause : ServiceStopCause) (stop : String → Option String) (s : ServicesState)
    (name other : String) (down : (s.stateOf other).up = false) :
    ((stopOne cause stop s name).stateOf other).up = false := by
  unfold stopOne
  dsimp only
  split
  · by_cases hit : other = name
    · rw [hit]
      exact congrArg ServiceState.up (stateOf_setState_self s name _)
    · exact (congrArg ServiceState.up (stateOf_setState_other s name other _ hit)).trans down
  · exact down

theorem stopOne_self (cause : ServiceStopCause) (stop : String → Option String) (s : ServicesState)
    (name : String) : ((stopOne cause stop s name).stateOf name).up = false := by
  unfold stopOne
  dsimp only
  split
  · exact congrArg ServiceState.up (stateOf_setState_self s name _)
  · rename_i down
    simpa using down

theorem stops_down (cause : ServiceStopCause) (stop : String → Option String) (other : String)
    (names : List String) : ∀ s : ServicesState, (s.stateOf other).up = false →
      ((names.foldl (stopOne cause stop) s).stateOf other).up = false := by
  induction names with
  | nil => intro s down; exact down
  | cons name rest ih => intro s down; exact ih _ (stopOne_down cause stop s name other down)

theorem stops_named (cause : ServiceStopCause) (stop : String → Option String) (other : String)
    (names : List String) : ∀ s : ServicesState, other ∈ names →
      ((names.foldl (stopOne cause stop) s).stateOf other).up = false := by
  induction names with
  | nil => intro s named; cases named
  | cons name rest ih =>
    intro s named
    by_cases hit : other = name
    · rw [hit]
      exact stops_down cause stop name rest _ (stopOne_self cause stop s name)
    · exact ih _ ((List.mem_cons.mp named).resolve_left hit)

/-- The run's end leaves no service up. -/
theorem close_none_up (s : ServicesState) (cause : ServiceStopCause) (stop : String → Option String)
    (name : String) : ((s.close cause stop).stateOf name).up = false := by
  unfold close
  by_cases named : name ∈ s.closeOrder
  · exact stops_named cause stop name _ _ named
  · apply stops_down
    have absent : s.states.lookup name = none := by
      rw [List.lookup_eq_none_iff]
      intro entry held
      simp only [closeOrder, List.mem_map, List.mem_mergeSort, not_exists, not_and] at named
      simpa using fun eq : name = entry.1 => named entry held eq.symm
    simp [stateOf, absent]

theorem stopOne_once {s : ServicesState} (h : Once s) (cause : ServiceStopCause)
    (stop : String → Option String) (name : String) : Once (stopOne cause stop s name) := by
  unfold stopOne
  dsimp only
  split
  · rename_i wasUp
    refine Once.stopped h name cause (stop name) rfl wasUp ?_ ?_
    · exact congrArg ServiceState.up (stateOf_setState_self s name _)
    · intro other differs
      exact congrArg ServiceState.up (stateOf_setState_other s name other _ differs)
  · exact h

theorem stops_once (cause : ServiceStopCause) (stop : String → Option String) (names : List String) :
    ∀ s : ServicesState, Once s → Once (names.foldl (stopOne cause stop) s) := by
  induction names with
  | nil => intro s h; exact h
  | cons name rest ih => intro s h; exact ih _ (stopOne_once h cause stop name)

theorem close_once {s : ServicesState} (h : Once s) (cause : ServiceStopCause)
    (stop : String → Option String) : Once (s.close cause stop) :=
  stops_once cause stop _ _ (h.congr (s' := { s with closed := true }) rfl fun _ => rfl)

/-- A restart stops the service when it is up and starts it again once it is down: it keeps it. -/
theorem restart_once (env : ServicesEnv) {s : ServicesState} (h : Once s) (name : String) (key : Key)
    (outside : RestartOutside) : Once (s.restart env name key outside).1 := by
  unfold restart
  split
  · exact h
  · split
    · exact h
    · have stopped := stopOne_once h .restart (fun _ => outside.stop) name
      apply ServicesConfig.start_once stopped
      · exact stopOne_self .restart _ s name
      · exact stopOne_self .restart _ s name

end ServicesState

/-- The states a run's services reach: from none, by tasks that come to hold the services
they claim, by restarts that Python tasks ask for, and by ends of the run, at any times and
whatever the starts and the stops do. -/
inductive ServicesConfig.Reachable (cfg : ServicesConfig) : ServicesState → Prop
  | none : cfg.Reachable {}
  | hold (env : ServicesEnv) (s : ServicesState) (task : Task) (outside : String → ServiceOutside) :
    cfg.Reachable s → cfg.Reachable (cfg.hold env s task outside).1
  | restart (env : ServicesEnv) (s : ServicesState) (name : String) (key : Key) (outside : RestartOutside) :
    cfg.Reachable s → cfg.Reachable (s.restart env name key outside).1
  | close (s : ServicesState) (cause : ServiceStopCause) (stop : String → Option String) :
    cfg.Reachable s → cfg.Reachable (s.close cause stop)

theorem ServicesConfig.Reachable.once {cfg : ServicesConfig} {s : ServicesState}
    (reached : cfg.Reachable s) : Once s := by
  induction reached with
  | none => intro name; simp [startsOf, stopsOf, ServicesState.stateOf]
  | hold env s task outside _ ih => exact cfg.hold_once env ih task outside
  | restart env s name key outside _ ih => exact restart_once env ih name key outside
  | close s cause stop _ ih => exact close_once ih cause stop

/-- In every state a run reaches, the service a claim name stands for runs once at a time:
`services.jsonl` shows at most one start that went well of the name more than its stops. A
service that is up is not started again, a restart stops it before it starts it, and none
starts after the run's end stopped it. -/
theorem ServicesConfig.Reachable.one_at_a_time {cfg : ServicesConfig} {s : ServicesState}
    (reached : cfg.Reachable s) (name : String) : startsOf name s.log ≤ stopsOf name s.log + 1 := by
  have := reached.once name
  split at this <;> omega

/-- The run's end stops every service that started: once it closed the services of a state the
run reached, `services.jsonl` shows a stop of each name for each start of it that went well,
the starts of restarts included. -/
theorem ServicesConfig.Reachable.close_stops_each {cfg : ServicesConfig} {s : ServicesState}
    (reached : cfg.Reachable s) (cause : ServiceStopCause) (stop : String → Option String) (name : String) :
    startsOf name (s.close cause stop).log = stopsOf name (s.close cause stop).log := by
  have balanced := close_once reached.once cause stop name
  rw [close_none_up s cause stop name] at balanced
  simpa using balanced

/-- info: 'Contraagent.ServicesConfig.Reachable.one_at_a_time' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms ServicesConfig.Reachable.one_at_a_time

/-- info: 'Contraagent.ServicesConfig.Reachable.close_stops_each' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms ServicesConfig.Reachable.close_stops_each

end Contraagent
