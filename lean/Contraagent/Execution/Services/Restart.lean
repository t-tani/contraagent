import Contraagent.Execution.Services.Order

/-!
# A restart that a Python task asks for

Of the description of `Services`: what a restart (`restart_service`) does to the service a claim
name stands for. While the run is not ending, the service stops when it is up, with the cause
`restart`, and then starts again in the run's own process, and the restart answers the address
the start gave (`restart_gave`), whether the service rested after a start that raised or not. A
start that raises fails the restart with what it raised and leaves the service down and resting,
as after any start that raised (`restart_raised`): a task that claims the name then fails until
the cool-off has passed (`acquire_resting`), and a later restart tries the start again. A name
that stands for no service, and a run that is ending, change nothing (`restart_noService`,
`restart_ending`), and a restart changes no other name's service (`restart_other`). Whatever the
restarts did, the run's end leaves the service down, with a stop for each of its starts that
went well, the restart's included (`Reachable.restart_ends_with_run`).
-/

namespace Contraagent

namespace ServicesState

/-- What a restart writes before its start: the stop of the service, with the cause `restart`
and what the stop raised, when it is up; nothing when it is down. -/
def restartStops (s : ServicesState) (name : String) (stop : Option String) : List ServiceEvent :=
  if (s.stateOf name).up then [.stop name .restart stop] else []

theorem stopOne_log (cause : ServiceStopCause) (stop : String → Option String) (s : ServicesState)
    (name : String) :
    (stopOne cause stop s name).log =
      (if (s.stateOf name).up then [.stop name cause (stop name)] else []) ++ s.log := by
  unfold stopOne
  dsimp only
  split <;> simp_all

theorem stopOne_starts_count (cause : ServiceStopCause) (stop : String → Option String) (s : ServicesState)
    (name : String) : (stopOne cause stop s name).starts = s.starts := by
  unfold stopOne
  dsimp only
  split <;> rfl

/-- A name that stands for no service: the restart fails, and nothing changes. -/
theorem restart_noService (env : ServicesEnv) (s : ServicesState) (name : String) (key : Key)
    (outside : RestartOutside) (none : env.stands name = false) :
    s.restart env name key outside = (s, .error (.noService name)) := by
  simp [restart, none]

/-- Once the run's end closed the services, or while a signal stops the run, a restart fails,
and nothing stops and nothing starts. -/
theorem restart_ending (env : ServicesEnv) (s : ServicesState) (name : String) (key : Key)
    (outside : RestartOutside) (stands : env.stands name = true)
    (ending : s.closed = true ∨ outside.refused = true) :
    s.restart env name key outside = (s, .error (.ending name)) := by
  have stops : (s.closed || outside.refused) = true := by
    rcases ending with closed | refused <;> simp [*]
  simp [restart, stands, stops]

theorem start_gave (s : ServicesState) (name : String) (key : Key) (state : ServiceState)
    (address : Option String) :
    (ServicesConfig.start s name key state (.gave address)).2 = .ok address ∧
      (ServicesConfig.start s name key state (.gave address)).1.stateOf name =
        { state with up := true, address := address, started := s.starts + 1 } ∧
      (ServicesConfig.start s name key state (.gave address)).1.log = .start name key address none :: s.log :=
  ⟨rfl, stateOf_setState_self s name _, rfl⟩

theorem start_raised_state (s : ServicesState) (name : String) (key : Key) (state : ServiceState)
    (error : String) (failedAt : Time) :
    (ServicesConfig.start s name key state (.raised error failedAt)).2 = .error (.notStarted name error) ∧
      (ServicesConfig.start s name key state (.raised error failedAt)).1.stateOf name =
        { state with failed := some error, failedAt := failedAt } ∧
      (ServicesConfig.start s name key state (.raised error failedAt)).1.log =
        .start name key none (some error) :: s.log :=
  ⟨rfl, stateOf_setState_self s name _, rfl⟩

/-- What a restart does once the name stands for a service and the run is not ending: the stop,
then the start. -/
theorem restart_going (env : ServicesEnv) (s : ServicesState) (name : String) (key : Key)
    (outside : RestartOutside) (stands : env.stands name = true) (going : s.closed = false)
    (free : outside.refused = false) :
    s.restart env name key outside =
      ServicesConfig.start (stopOne .restart (fun _ => outside.stop) s name) name key
        { (stopOne .restart (fun _ => outside.stop) s name).stateOf name with failed := none } outside.start := by
  simp [restart, stands, going, free]

theorem restartStops_log (s : ServicesState) (name : String) (stop : Option String) :
    (stopOne .restart (fun _ => stop) s name).log = s.restartStops name stop ++ s.log := by
  rw [stopOne_log, restartStops]

/-- A restart that went well: the service of `name` stopped, when it was up, before it started
again, as the latest started; it is up with the address its start gave, which the restart
answers, and rests no more. -/
theorem restart_gave (env : ServicesEnv) (s : ServicesState) (name : String) (key : Key)
    (outside : RestartOutside) (address : Option String) (stands : env.stands name = true)
    (going : s.closed = false) (free : outside.refused = false) (gave : outside.start = .gave address) :
    (s.restart env name key outside).2 = .ok address ∧
      ((s.restart env name key outside).1.stateOf name).up = true ∧
      ((s.restart env name key outside).1.stateOf name).address = address ∧
      ((s.restart env name key outside).1.stateOf name).failed = none ∧
      ((s.restart env name key outside).1.stateOf name).started = s.starts + 1 ∧
      (s.restart env name key outside).1.log =
        .start name key address none :: (s.restartStops name outside.stop ++ s.log) := by
  rw [restart_going env s name key outside stands going free, gave]
  obtain ⟨answer, state, log⟩ := start_gave (stopOne .restart (fun _ => outside.stop) s name) name key
    { (stopOne .restart (fun _ => outside.stop) s name).stateOf name with failed := none } address
  rw [answer, state, log, restartStops_log, stopOne_starts_count]
  exact ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩

/-- A restart whose start raised: the service of `name` stopped, when it was up, and is down
and resting with what its start raised and when; the restart fails with it. -/
theorem restart_raised (env : ServicesEnv) (s : ServicesState) (name : String) (key : Key)
    (outside : RestartOutside) (error : String) (failedAt : Time) (stands : env.stands name = true)
    (going : s.closed = false) (free : outside.refused = false)
    (raised : outside.start = .raised error failedAt) :
    (s.restart env name key outside).2 = .error (.notStarted name error) ∧
      ((s.restart env name key outside).1.stateOf name).up = false ∧
      ((s.restart env name key outside).1.stateOf name).failed = some error ∧
      ((s.restart env name key outside).1.stateOf name).failedAt = failedAt ∧
      (s.restart env name key outside).1.log =
        .start name key none (some error) :: (s.restartStops name outside.stop ++ s.log) := by
  rw [restart_going env s name key outside stands going free, raised]
  obtain ⟨answer, state, log⟩ := start_raised_state (stopOne .restart (fun _ => outside.stop) s name) name key
    { (stopOne .restart (fun _ => outside.stop) s name).stateOf name with failed := none } error failedAt
  rw [answer, state, log, restartStops_log]
  exact ⟨rfl, stopOne_self .restart (fun _ => outside.stop) s name, rfl, rfl, rfl⟩

/-- A restart changes no other name's service. -/
theorem restart_other (env : ServicesEnv) (s : ServicesState) (name other : String) (key : Key)
    (outside : RestartOutside) (differs : other ≠ name) :
    (s.restart env name key outside).1.stateOf other = s.stateOf other := by
  unfold restart
  split
  · rfl
  · split
    · rfl
    · cases outside.start with
      | gave address =>
        exact (stateOf_setState_other _ name other _ differs).trans
          (stopOne_other .restart (fun _ => outside.stop) s name other differs)
      | raised error failedAt =>
        exact (stateOf_setState_other _ name other _ differs).trans
          (stopOne_other .restart (fun _ => outside.stop) s name other differs)

end ServicesState

/-- A service that a restart started ends with the run: once the run's end closed the services
of the state a restart reached, the service of `name` is down, and `services.jsonl` shows a stop
of the name for each start of it that went well, the restart's included. -/
theorem ServicesConfig.Reachable.restart_ends_with_run {cfg : ServicesConfig} {s : ServicesState}
    (reached : cfg.Reachable s) (env : ServicesEnv) (name : String) (key : Key)
    (outside : RestartOutside) (cause : ServiceStopCause) (stop : String → Option String) :
    (((s.restart env name key outside).1.close cause stop).stateOf name).up = false ∧
      startsOf name ((s.restart env name key outside).1.close cause stop).log =
        stopsOf name ((s.restart env name key outside).1.close cause stop).log :=
  ⟨ServicesState.close_none_up _ cause stop name,
    (reached.restart env s name key outside).close_stops_each cause stop name⟩

/-- info: 'Contraagent.ServicesConfig.Reachable.restart_ends_with_run' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms ServicesConfig.Reachable.restart_ends_with_run

end Contraagent
