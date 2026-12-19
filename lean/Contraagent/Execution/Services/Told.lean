import Contraagent.Execution.Services.Once

/-!
# The cause a service's stop reads

Of the description of `Services`: the cause that the stop of a service is given to read
(`service_stop_cause`) is the cause that `services.jsonl` records with that stop. Each step
keeps the two in step (`stopOne_toldRecorded`, `hold_toldRecorded`, `restart_toldRecorded`,
`close_toldRecorded`), so in every state the run reaches, the causes the stops were given,
with the services' names and the latest first, are the stops that `services.jsonl` records,
in the same order (`Reachable.told_recorded`): a stop reads the cause recorded with it, and
no stop is recorded that its service was not given the cause of. A start writes no stop and
gives no cause.
-/

namespace Contraagent

/-- The stops a log records, each with the name of its service and its cause, in the log's
order. -/
def recordedStops : List ServiceEvent → List (String × ServiceStopCause)
  | [] => []
  | .stop name cause _ :: rest => (name, cause) :: recordedStops rest
  | .start .. :: rest => recordedStops rest

namespace ServicesState

/-- The causes the stops of the services were given are the stops `services.jsonl` records. -/
def ToldRecorded (s : ServicesState) : Prop :=
  s.told = recordedStops s.log

theorem setState_toldRecorded {s : ServicesState} (h : s.ToldRecorded) (name : String)
    (state : ServiceState) : (s.setState name state).ToldRecorded := h

/-- A service's stop is given the cause that `services.jsonl` records with it. -/
theorem stopOne_toldRecorded {s : ServicesState} (h : s.ToldRecorded) (cause : ServiceStopCause)
    (stop : String → Option String) (name : String) : (s.stopOne cause stop name).ToldRecorded := by
  unfold stopOne
  dsimp only
  split
  · show (name, cause) :: s.told = recordedStops (.stop name cause (stop name) :: s.log)
    rw [recordedStops, h]
  · exact h

theorem close_toldRecorded {s : ServicesState} (h : s.ToldRecorded) (cause : ServiceStopCause)
    (stop : String → Option String) : (s.close cause stop).ToldRecorded := by
  unfold close
  have keep : ∀ (names : List String) (t : ServicesState), t.ToldRecorded →
      (names.foldl (stopOne cause stop) t).ToldRecorded := by
    intro names
    induction names with
    | nil => intro t ht; exact ht
    | cons name rest ih => intro t ht; exact ih _ (stopOne_toldRecorded ht cause stop name)
  exact keep _ _ h

end ServicesState

namespace ServicesConfig

/-- A start writes a start and gives no cause. -/
theorem start_toldRecorded {s : ServicesState} (h : s.ToldRecorded) (name : String) (key : Key)
    (state : ServiceState) (answer : StartAnswer) : (start s name key state answer).1.ToldRecorded := by
  cases answer with
  | raised error failedAt =>
    show s.told = recordedStops (.start name key none (some error) :: s.log)
    rw [recordedStops]; exact h
  | gave address =>
    show s.told = recordedStops (.start name key address none :: s.log)
    rw [recordedStops]; exact h

theorem acquire_toldRecorded (cfg : ServicesConfig) {s : ServicesState} (h : s.ToldRecorded)
    (name : String) (key : Key) (outside : ServiceOutside) :
    (cfg.acquire s name key outside).1.ToldRecorded := by
  unfold acquire
  dsimp only
  split
  · exact h
  · have h' := ServicesState.setState_toldRecorded h name { s.stateOf name with failed := none }
    split
    · exact h'
    · split
      · exact h'
      · exact start_toldRecorded h' name key _ outside.start

theorem acquireAll_toldRecorded (cfg : ServicesConfig) (key : Key) (outside : String → ServiceOutside) :
    ∀ (names : List String) (s : ServicesState) (held : List (String × Option String)),
      s.ToldRecorded → (cfg.acquireAll key outside s names held).1.ToldRecorded := by
  intro names
  induction names with
  | nil => intro s held h; exact h
  | cons name rest ih =>
    intro s held h
    unfold acquireAll
    have step := cfg.acquire_toldRecorded h name key (outside name)
    split
    · next s' failure eq => rw [eq] at step; exact step
    · next s' address eq => rw [eq] at step; exact ih s' _ step

theorem hold_toldRecorded (cfg : ServicesConfig) (env : ServicesEnv) {s : ServicesState}
    (h : s.ToldRecorded) (task : Task) (outside : String → ServiceOutside) :
    (cfg.hold env s task outside).1.ToldRecorded := by
  unfold hold
  dsimp only
  split
  · exact h
  · split
    · exact h
    · exact cfg.acquireAll_toldRecorded task.key outside _ s [] h

end ServicesConfig

namespace ServicesState

theorem restart_toldRecorded (env : ServicesEnv) {s : ServicesState} (h : s.ToldRecorded)
    (name : String) (key : Key) (outside : RestartOutside) :
    (s.restart env name key outside).1.ToldRecorded := by
  unfold restart
  split
  · exact h
  · split
    · exact h
    · exact ServicesConfig.start_toldRecorded (stopOne_toldRecorded h .restart _ name) name key _ outside.start

end ServicesState

/-- The promise of `service_stop_cause`: in every state the run reaches, the causes that the
stops of the services were given, with the services' names and the latest first, are the
stops that `services.jsonl` records, in the same order. -/
theorem ServicesConfig.Reachable.told_recorded {cfg : ServicesConfig} {s : ServicesState}
    (reached : cfg.Reachable s) : s.told = recordedStops s.log := by
  induction reached with
  | none => rfl
  | hold env s task outside _ ih => exact cfg.hold_toldRecorded env ih task outside
  | restart env s name key outside _ ih => exact ServicesState.restart_toldRecorded env ih name key outside
  | close s cause stop _ ih => exact ServicesState.close_toldRecorded ih cause stop

/-- info: 'Contraagent.ServicesConfig.Reachable.told_recorded' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms ServicesConfig.Reachable.told_recorded

end Contraagent
