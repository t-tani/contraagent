import Contraagent.Execution.Runner.Spend
import Contraagent.Execution.Runner.Deferred

/-!
# An attempt keeps to the run spend cap

Of the description of an attempt's walk, under the run spend cap: every hop the attempt
launched was launched in a round that did not find the run spent out as it began, and whose
reservation was granted (`runWithFailover_granted`), so it ran under a cost cap no greater than
its grant (`Spend.limitUnder_le_grant`). An attempt whose first round finds the run spent out as
it begins, while the task may still spend, ends deferred with cause `run_spend` before it asks
the breaker for a hop, so it leaves the breaker as it was and takes no probe
(`runWithFailover_runSpentBegun`). An attempt whose first reservation finds the run spent out
launches nothing (`runWithFailover_spentOut_first`); when it got that far, past the task's own
spend cap and with a hop to launch on, it ends deferred with cause `run_spend`
(`runWithFailover_runSpent`). A deferred result is one after which no fresh attempt follows and
which the journal does not get (`again_deferred`, `attemptsFrom_deferred`), so the task is
deferred, as a task whose every hop rests on its quota is. No fresh attempt follows an attempt
after which the run spent its cap either (`again_afterRunSpend`).

These hold whatever the launches give, whichever credentials rest and whatever other tasks do to
the breaker.
-/

namespace Contraagent

/-- Every hop on the walk's trail was launched in a round that did not find the run spent out as
it began and whose reservation was granted: the launch numbered `i` read `outside i`. -/
def Walk.Granted (outside : Nat → HopOutside) (w : Walk) : Prop :=
  ∀ i, i < w.trail.length → (outside i).runSpent = false ∧ ∃ amount, (outside i).grant = some amount

theorem Walk.Granted.same {outside : Nat → HopOutside} {w w' : Walk} (h : w.Granted outside)
    (trail : w'.trail = w.trail) : w'.Granted outside := by
  intro i lt
  rw [trail] at lt
  exact h i lt

/-- A launch in a round that did not find the run spent out and whose reservation was granted
keeps `Granted`. -/
theorem Walk.Granted.launchedOn {outside : Nat → HopOutside} {w : Walk} (h : w.Granted outside)
    (label : String) (launched : Launched) (amount : Option Cost)
    (begun : (outside w.trail.length).runSpent = false)
    (granted : (outside w.trail.length).grant = some amount) : (w.launchedOn label launched).Granted outside := by
  intro i lt
  simp only [Walk.launchedOn, List.length_append, List.length_cons, List.length_nil] at lt
  by_cases earlier : i < w.trail.length
  · exact h i earlier
  · have : i = w.trail.length := by omega
    rw [this]
    exact ⟨begun, amount, granted⟩

theorem Walk.Trailed.same {w w' : Walk} (h : w.Trailed) (trail : w'.trail = w.trail) (last : w'.last = w.last) :
    w'.Trailed :=
  ⟨by rw [last, trail]; exact h.last_hops, by rw [last, trail]; exact h.none_empty⟩

theorem Walk.Trailed.launchedOn (w : Walk) (label : String) (launched : Launched) :
    (w.launchedOn label launched).Trailed := by
  refine ⟨?_, ?_⟩
  · intro r held
    simp only [Walk.launchedOn, Option.some.injEq] at held
    subst held
    rfl
  · intro held
    simp [Walk.launchedOn] at held

namespace RouterConfig

/-- Every hop a walk launched had its reservation granted: when the walk ends, its result holds
a trail each launch of which was launched in a round whose reservation was granted. -/
theorem walk_granted (cfg : RouterConfig) (outside : Nat → HopOutside) :
    ∀ (fuel : Nat) (w : Walk) (s s' : RouterState) (result : AttemptResult), w.Trailed → w.Granted outside →
      cfg.walk outside fuel w s = (s', some result) →
      ∃ v : Walk, v.Granted outside ∧ result.hops = v.trail := by
  intro fuel
  induction fuel with
  | zero => intro w s s' result _ _ ended; simp [walk] at ended
  | succ fuel ih =>
    intro w s s' result trailed granted ended
    unfold walk at ended
    dsimp only at ended
    split at ended
    · simp only [Prod.mk.injEq, Option.some.injEq] at ended
      exact ⟨w, granted, by rw [← ended.2]; exact Walk.spentOut_hops trailed⟩
    split at ended
    · simp only [Prod.mk.injEq, Option.some.injEq] at ended
      exact ⟨w, granted, by rw [← ended.2]; exact Walk.runSpentOut_hops trailed⟩
    · rename_i notSpent
      have begun : (outside w.trail.length).runSpent = false := by simpa using notSpent
      split at ended
      · rename_i s₁ early chosen
        simp only [Prod.mk.injEq, Option.some.injEq] at ended
        exact ⟨w, granted, by rw [← ended.2]; exact (cfg.choose_hops _ w s trailed).1 s₁ early chosen⟩
      · rename_i s₁ w₁ route chosen
        obtain ⟨_, trail₁, last₁⟩ := (cfg.choose_hops _ w s trailed).2 s₁ w₁ route chosen
        have trailed₁ : w₁.Trailed := trailed.same trail₁ last₁
        have granted₁ : w₁.Granted outside := granted.same trail₁
        split at ended
        · simp only [Prod.mk.injEq, Option.some.injEq] at ended
          exact ⟨w₁, granted₁, by rw [← ended.2]; exact Walk.runSpentOut_hops trailed₁⟩
        · rename_i amount isGranted
          have after := granted₁.launchedOn (cfg.labelOf route) ((outside w.trail.length).launch route w₁.spend)
            amount (by rw [trail₁]; exact begun) (by rw [trail₁]; exact isGranted)
          split at ended
          · rename_i s₂ late went
            simp only [Prod.mk.injEq, Option.some.injEq] at ended
            exact ⟨_, after, by rw [← ended.2]; exact (cfg.landed_hops _ w₁ route s₁).1 s₂ late went⟩
          · rename_i s₂ w₂ went
            obtain ⟨_, trail₂, last₂⟩ := (cfg.landed_hops _ w₁ route s₁).2 s₂ w₂ went
            exact ih w₂ s₂ s' result
              ((Walk.Trailed.launchedOn w₁ _ _).same trail₂ last₂) (after.same trail₂) ended

/-- Every hop an attempt launched was launched in a round that did not find the run spent out as
it began, and had its reservation under the run spend cap granted: the launch numbered `i` was
launched in a round that read a grant. -/
theorem runWithFailover_granted (cfg : RouterConfig) (outside : Nat → HopOutside) (spend : Spend)
    (runSpent : Bool) (s s' : RouterState) (result : AttemptResult)
    (ended : cfg.runWithFailover outside spend runSpent s = (s', some result)) :
    ∀ i, i < result.hops.length → (outside i).runSpent = false ∧ ∃ amount, (outside i).grant = some amount := by
  unfold runWithFailover at ended
  revert ended
  cases walked : cfg.walk outside cfg.rounds { spend := spend } s with
  | mk s₁ r =>
    intro ended
    cases r with
    | none => simp at ended
    | some r =>
      simp only [Option.map_some, Prod.mk.injEq, Option.some.injEq] at ended
      have trailed : ({ spend := spend } : Walk).Trailed := ⟨fun _ held => (by cases held), fun _ => rfl⟩
      have granted : ({ spend := spend } : Walk).Granted outside := fun i lt => by simp at lt
      obtain ⟨v, hv, hops⟩ := cfg.walk_granted outside cfg.rounds { spend := spend } s s₁ r trailed granted walked
      rw [← ended.2, AttemptResult.afterRunSpend_hops, AttemptResult.afterSpend_hops, hops]
      exact hv

/-- An attempt whose first reservation under the run spend cap finds the run spent out launches
nothing. -/
theorem runWithFailover_spentOut_first (cfg : RouterConfig) (outside : Nat → HopOutside) (spend : Spend)
    (runSpent : Bool) (s s' : RouterState) (result : AttemptResult) (spent : (outside 0).grant = none)
    (ended : cfg.runWithFailover outside spend runSpent s = (s', some result)) : result.hops = [] := by
  cases hops : result.hops with
  | nil => rfl
  | cons hop rest =>
    obtain ⟨_, amount, granted⟩ := cfg.runWithFailover_granted outside spend runSpent s s' result ended 0 (by simp [hops])
    rw [spent] at granted
    cases granted

/-- An attempt that finds the run spent out as its first round begins, while the task may still
spend, is deferred with cause `run_spend` before the round asks the breaker for a hop: it
launched nothing, passed over no hop, and leaves the breaker as it was, so it takes no probe. -/
theorem runWithFailover_runSpentBegun (cfg : RouterConfig) (outside : Nat → HopOutside) (spend : Spend)
    (runSpent : Bool) (s : RouterState) (admitted : spend.admits = true) (begun : (outside 0).runSpent = true) :
    cfg.runWithFailover outside spend runSpent s
      = (s, some (({ ok := false, stop := Stop.deferred, cause := some runSpendCause } : AttemptResult).afterRunSpend
          runSpent)) := by
  have first : cfg.walk outside cfg.rounds { spend := spend } s
      = (s, some { ok := false, stop := Stop.deferred, cause := some runSpendCause }) := by
    unfold rounds
    rw [show 2 * cfg.routes.length + 1 = (2 * cfg.routes.length) + 1 from rfl]
    unfold walk
    simp only [List.length_nil, admitted, Bool.not_true, Bool.false_eq_true, ↓reduceIte, begun]
    rfl
  unfold runWithFailover
  rw [first]
  simp only [Option.map_some, AttemptResult.afterSpend, AttemptResult.cost, List.map_nil, List.sum_nil]
  have same : spend.charge 0 = spend := by cases spend; simp [Spend.charge]
  rw [same, admitted]
  rfl

/-- An attempt that is spent out before its first launch is deferred and launched nothing: when
the task may still spend, its first round does not find the run spent out as it begins, finds a
hop to launch on, and the reservation before that launch finds the run spent out, the attempt
ends deferred, with cause `run_spend`, the hops it passed over, and no launch. -/
theorem runWithFailover_runSpent (cfg : RouterConfig) (outside : Nat → HopOutside) (spend : Spend)
    (runSpent : Bool) (s s₁ : RouterState) (w : Walk) (route : Route) (admitted : spend.admits = true)
    (begun : (outside 0).runSpent = false)
    (chosen : cfg.choose (outside 0) { spend := spend } s = (s₁, .inr (w, route)))
    (spent : (outside 0).grant = none) :
    cfg.runWithFailover outside spend runSpent s
      = (s₁, some (({ ok := false, stop := Stop.deferred, skippedHops := w.skipped, cause := some runSpendCause }
          : AttemptResult).afterRunSpend runSpent)) := by
  have last : w.last = none := cfg.choose_last _ { spend := spend } w route s s₁ chosen
  have first : cfg.walk outside cfg.rounds { spend := spend } s
      = (s₁, some { ok := false, stop := Stop.deferred, skippedHops := w.skipped, cause := some runSpendCause }) := by
    unfold rounds
    rw [show 2 * cfg.routes.length + 1 = (2 * cfg.routes.length) + 1 from rfl]
    unfold walk
    simp only [List.length_nil, admitted, Bool.not_true, Bool.false_eq_true, ↓reduceIte, begun, chosen, spent]
    unfold Walk.runSpentOut
    rw [last]
  unfold runWithFailover
  rw [first]
  simp only [Option.map_some, AttemptResult.afterSpend, AttemptResult.cost, List.map_nil, List.sum_nil]
  have same : spend.charge 0 = spend := by cases spend; simp [Spend.charge]
  rw [same, admitted]
  rfl

end RouterConfig

namespace RetryConfig

/-- No fresh attempt follows a deferred one, whatever the kind gives its attempts. -/
theorem again_deferred (cfg : RetryConfig) (result : AttemptResult) (deferred : result.stop = Stop.deferred) :
    cfg.again result = false := by
  simp [again, deferred]

/-- A deferred attempt is the task's last, and the journal gets none of it: the attempts of a task
whose next attempt is deferred end with that attempt's result. -/
theorem attemptsFrom_deferred {σ : Type} (cfg : RetryConfig) (run : Nat → σ → σ × AttemptResult)
    (left attempt : Nat) (surroundings : σ) (deferred : (run attempt surroundings).2.stop = Stop.deferred) :
    cfg.attemptsFrom run (left + 1) attempt surroundings
      = ((run attempt surroundings).1, [], some (run attempt surroundings).2) := by
  unfold attemptsFrom
  simp [deferred]

end RetryConfig

/-- info: 'Contraagent.RouterConfig.runWithFailover_runSpent' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms RouterConfig.runWithFailover_runSpent

/-- info: 'Contraagent.RouterConfig.runWithFailover_runSpentBegun' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms RouterConfig.runWithFailover_runSpentBegun

/-- info: 'Contraagent.RouterConfig.runWithFailover_granted' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms RouterConfig.runWithFailover_granted

end Contraagent
