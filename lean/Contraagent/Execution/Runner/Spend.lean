import Contraagent.Backends.Launch.Spend
import Contraagent.Execution.Runner.Attempts

/-!
# An attempt keeps to the task's spend cap

Of the description of an attempt's walk, for a task with a spend cap: every launch of the
attempt began while the task had spent less than its cap (`runWithFailover_begun`), and the
attempt leaves the task at most one overshoot past its cap (`runWithFailover_spent`),
whatever the launches give, whichever credentials rest, whatever other tasks do to the
breaker and whatever the run spend cap grants. The overshoot `δ` is how far one launch on a hop
may go past what the task may still spend as it begins. Its rounds each ask the spend cap, so
by `Spend.Launches.spent_le` that is again the overshoot of one launch: one API call of its
own model, or one subagent it waits for.

Of the attempts of a task (`RetryingRunner.run`): no fresh attempt follows one after which
the task spent its cap (`again_afterSpend`), nor one after which the run spent its run spend
cap (`again_afterRunSpend`), and the task's attempts together leave it at most one overshoot
past its cap (`attempts_spent`).
-/

namespace Contraagent

/-- What a walk keeps of the task's spend, from the spend `start` its attempt began with: the
cap, what its launches spent, each launch begun while the task spent less than the cap, and
its trail as the hops of its last result. -/
structure Walk.Spends (w : Walk) (start : Spend) (cap δ : Cost) : Prop where
  cap_eq : w.spend.cap = some cap
  spent_eq : w.spend.spent = start.spent + (w.trail.map (·.cost)).sum
  within : w.spend.spent ≤ cap + δ
  begun : ∀ i, i < w.trail.length → start.spent + ((w.trail.take i).map (·.cost)).sum < cap
  last_hops : ∀ r, w.last = some r → r.hops = w.trail
  none_empty : w.last = none → w.trail = []

/-- What a walk keeps of its trail: its last result holds the trail, and it holds no trail
before its first result. -/
structure Walk.Trailed (w : Walk) : Prop where
  last_hops : ∀ r, w.last = some r → r.hops = w.trail
  none_empty : w.last = none → w.trail = []

theorem Walk.Spends.trailed {w : Walk} {start : Spend} {cap δ : Cost} (h : w.Spends start cap δ) : w.Trailed :=
  ⟨h.last_hops, h.none_empty⟩

/-- A walk that keeps its spend, its trail and its last result keeps `Spends`. -/
theorem Walk.Spends.same {w w' : Walk} {start : Spend} {cap δ : Cost} (h : w.Spends start cap δ)
    (spend : w'.spend = w.spend) (trail : w'.trail = w.trail) (last : w'.last = w.last) :
    w'.Spends start cap δ := by
  refine ⟨?_, ?_, ?_, ?_, ?_, ?_⟩
  · rw [spend]; exact h.cap_eq
  · rw [spend, trail]; exact h.spent_eq
  · rw [spend]; exact h.within
  · rw [trail]; exact h.begun
  · rw [last, trail]; exact h.last_hops
  · rw [last, trail]; exact h.none_empty

/-- A result that waits for an answer keeps the launches of the result it waits from. -/
theorem AttemptResult.waiting_hops (result : AttemptResult) (asked : Option Nat) :
    (result.waiting asked).hops = result.hops := by
  cases asked <;> rfl

theorem own_hops (result : AttemptResult) (ran : Option (AttemptResult × String)) :
    (own result ran).hops = result.hops := by
  unfold own
  split
  · split <;> rfl
  · rfl

theorem Walk.ended_hops (w : Walk) (label : String) (r : AttemptResult) (last : w.last = some r) :
    (w.ended label).hops = r.hops := by
  simp [Walk.ended, last]

theorem AttemptResult.afterSpend_hops (r : AttemptResult) (spend : Spend) :
    (r.afterSpend spend).hops = r.hops := by
  unfold AttemptResult.afterSpend; split <;> rfl

theorem AttemptResult.afterSpend_cost (r : AttemptResult) (spend : Spend) :
    (r.afterSpend spend).cost = r.cost := by
  simp [AttemptResult.cost, AttemptResult.afterSpend_hops]

theorem AttemptResult.afterRunSpend_hops (r : AttemptResult) (runSpent : Bool) :
    (r.afterRunSpend runSpent).hops = r.hops := by
  unfold AttemptResult.afterRunSpend; split <;> rfl

theorem AttemptResult.afterRunSpend_cost (r : AttemptResult) (runSpent : Bool) :
    (r.afterRunSpend runSpent).cost = r.cost := by
  simp [AttemptResult.cost, AttemptResult.afterRunSpend_hops]

/-- The result of an attempt that ends because the task spent its cap holds the walk's trail. -/
theorem Walk.spentOut_hops {w : Walk} (h : w.Trailed) : w.spentOut.hops = w.trail := by
  unfold Walk.spentOut
  split
  · rename_i last hop held _
    rw [own_hops]; exact h.last_hops last held
  · rename_i last held _
    rw [own_hops]; exact h.last_hops last held
  · rfl

/-- The result of an attempt that ends because the run spent its run spend cap holds the walk's
trail: none when the attempt launched nothing. -/
theorem Walk.runSpentOut_hops {w : Walk} (h : w.Trailed) : w.runSpentOut.hops = w.trail := by
  unfold Walk.runSpentOut
  split
  · exact Walk.spentOut_hops h
  · rename_i nothing
    exact (h.none_empty nothing).symm

/-- A walk after a launch it was admitted to, costing at most `δ` past what the task may still
spend, keeps `Spends`. -/
theorem Walk.Spends.launchedOn {w : Walk} {start : Spend} {cap δ : Cost} (h : w.Spends start cap δ)
    (label : String) (launched : Launched) (admitted : w.spend.admits = true)
    (within : ∀ left, w.spend.remaining = some left → launched.cost ≤ left + δ) :
    (w.launchedOn label launched).Spends start cap δ := by
  have below := (Spend.admits_iff w.spend cap h.cap_eq).mp admitted
  have left : w.spend.remaining = some (cap - w.spend.spent) := by simp [Spend.remaining, h.cap_eq]
  have cost := within _ left
  have spent := h.spent_eq
  refine ⟨?_, ?_, ?_, ?_, ?_, ?_⟩
  · simp [Walk.launchedOn, h.cap_eq]
  · simp only [Walk.launchedOn, Spend.charge_spent, List.map_append, List.map_cons, List.map_nil,
      List.sum_append, List.sum_cons, List.sum_nil]
    unfold Cost at *; omega
  · simp only [Walk.launchedOn, Spend.charge_spent]
    unfold Cost at *; omega
  · intro i lt
    simp only [Walk.launchedOn, List.length_append, List.length_cons, List.length_nil] at lt
    simp only [Walk.launchedOn]
    by_cases earlier : i < w.trail.length
    · rw [List.take_append_of_le_length (Nat.le_of_lt earlier)]
      exact h.begun i earlier
    · have : i = w.trail.length := by omega
      rw [this, List.take_left]
      unfold Cost at *; omega
  · intro r held
    simp only [Walk.launchedOn, Option.some.injEq] at held
    subst held
    rfl
  · intro held
    simp [Walk.launchedOn] at held

namespace RouterConfig

/-- A round that ends the attempt before its launch gives a result that holds the walk's
trail; one that goes on to its launch keeps the walk's spend, trail and last result. -/
theorem choose_hops (cfg : RouterConfig) (out : HopOutside) (w : Walk) (s : RouterState) (h : w.Trailed) :
    (∀ s' r, cfg.choose out w s = (s', .inl r) → r.hops = w.trail) ∧
      (∀ s' w' route, cfg.choose out w s = (s', .inr (w', route)) →
        w'.spend = w.spend ∧ w'.trail = w.trail ∧ w'.last = w.last) := by
  constructor
  · intro s' r chosen
    unfold choose at chosen
    split at chosen
    · rename_i last cancelled
      simp only [Prod.mk.injEq, Sum.inl.injEq] at chosen
      have held : w.last = some last := by
        split at cancelled
        · exact cancelled
        · cases cancelled
      rw [← chosen.2, own_hops]
      exact h.last_hops last held
    · dsimp only at chosen
      split at chosen
      · simp only [Prod.mk.injEq, Sum.inl.injEq] at chosen
        rw [← chosen.2]
      · split at chosen
        · rename_i skipped _
          simp only [Prod.mk.injEq, Sum.inl.injEq] at chosen
          cases last : w.last with
          | none =>
            rw [last] at chosen
            dsimp only at chosen
            rw [← chosen.2, h.none_empty last]
            unfold passedOver
            split <;> rfl
          | some held =>
            rw [last] at chosen
            dsimp only at chosen
            rw [← chosen.2, own_hops]
            exact h.last_hops held last
        · cases chosen
  · intro s' w' route chosen
    unfold choose at chosen
    split at chosen
    · cases chosen
    · dsimp only at chosen
      split at chosen
      · cases chosen
      · split at chosen
        · cases chosen
        · simp only [Prod.mk.injEq, Sum.inr.injEq] at chosen
          rw [← chosen.2.1]
          exact ⟨rfl, rfl, rfl⟩

/-- A round after its launch on `route` gives, when it ends the attempt, a result that holds
the trail with that launch; when it goes on, a walk with the spend, the trail and the last
result the launch left. -/
theorem landed_hops (cfg : RouterConfig) (out : HopOutside) (w : Walk) (route : Route) (s : RouterState) :
    let after := w.launchedOn (cfg.labelOf route) (out.launch route w.spend)
    (∀ s' r, cfg.landed out w route s = (s', .inl r) → r.hops = after.trail) ∧
      (∀ s' w', cfg.landed out w route s = (s', .inr w') →
        w'.spend = after.spend ∧ w'.trail = after.trail ∧ w'.last = after.last) := by
  intro after
  have ended : ∀ (v : Walk) label, v.last = after.last → (v.ended label).hops = after.trail := by
    intro v label same
    simp [Walk.ended, same, after, Walk.launchedOn]
  constructor
  · intro s' r went
    unfold landed at went
    dsimp only at went
    split at went
    · split at went
      · simp only [Prod.mk.injEq, Sum.inl.injEq] at went
        rw [← went.2, own_hops]
        exact ended after _ rfl
      · cases went
    · split at went
      · simp only [Prod.mk.injEq, Sum.inl.injEq] at went
        rw [← went.2, AttemptResult.waiting_hops]
        exact ended after _ rfl
      · split at went
        · split at went
          · simp only [Prod.mk.injEq, Sum.inl.injEq] at went
            rw [← went.2, own_hops]
            exact ended { after with hops := after.hops + 1 } _ rfl
          · cases went
        · split at went
          · simp only [Prod.mk.injEq, Sum.inl.injEq] at went
            rw [← went.2]
            exact ended { after with hops := after.hops + 1 } _ rfl
          · cases went
  · intro s' w' went
    unfold landed at went
    dsimp only at went
    split at went
    · split at went
      · cases went
      · simp only [Prod.mk.injEq, Sum.inr.injEq] at went
        rw [← went.2]
        exact ⟨rfl, rfl, rfl⟩
    · split at went
      · cases went
      · split at went
        · split at went
          · cases went
          · simp only [Prod.mk.injEq, Sum.inr.injEq] at went
            rw [← went.2]
            exact ⟨rfl, rfl, rfl⟩
        · split at went
          · cases went
          · simp only [Prod.mk.injEq, Sum.inr.injEq] at went
            rw [← went.2]
            exact ⟨rfl, rfl, rfl⟩

/-- The launches of a walk keep to the task's spend: when the walk ends, its result holds a
trail each launch of which began while the task spent less than its cap, and with which the
task spent at most `δ` past its cap. Each launch costs at most `δ` past what the task may
still spend as it begins. -/
theorem walk_spends (cfg : RouterConfig) (outside : Nat → HopOutside) (start : Spend) (cap δ : Cost)
    (costs : ∀ round route (spend : Spend) left, spend.remaining = some left →
      ((outside round).launch route spend).cost ≤ left + δ) :
    ∀ (fuel : Nat) (w : Walk) (s s' : RouterState) (result : AttemptResult), w.Spends start cap δ →
      cfg.walk outside fuel w s = (s', some result) →
      ∃ v : Walk, v.Spends start cap δ ∧ result.hops = v.trail := by
  intro fuel
  induction fuel with
  | zero => intro w s s' result _ ended; simp [walk] at ended
  | succ fuel ih =>
    intro w s s' result h ended
    unfold walk at ended
    dsimp only at ended
    split at ended
    · simp only [Prod.mk.injEq, Option.some.injEq] at ended
      exact ⟨w, h, by rw [← ended.2]; exact Walk.spentOut_hops h.trailed⟩
    · rename_i admits
      have admitted : w.spend.admits = true := by simpa using admits
      split at ended
      · simp only [Prod.mk.injEq, Option.some.injEq] at ended
        exact ⟨w, h, by rw [← ended.2]; exact Walk.runSpentOut_hops h.trailed⟩
      split at ended
      · rename_i s₁ early chosen
        simp only [Prod.mk.injEq, Option.some.injEq] at ended
        exact ⟨w, h, by rw [← ended.2]; exact (cfg.choose_hops _ w s h.trailed).1 s₁ early chosen⟩
      · rename_i s₁ w₁ route chosen
        obtain ⟨spend₁, trail₁, last₁⟩ := (cfg.choose_hops _ w s h.trailed).2 s₁ w₁ route chosen
        have h₁ : w₁.Spends start cap δ := h.same spend₁ trail₁ last₁
        have admitted₁ : w₁.spend.admits = true := by rw [spend₁]; exact admitted
        have after := h₁.launchedOn (cfg.labelOf route) ((outside w.trail.length).launch route w₁.spend) admitted₁
          (fun left is => costs _ route w₁.spend left is)
        split at ended
        · simp only [Prod.mk.injEq, Option.some.injEq] at ended
          exact ⟨w₁, h₁, by rw [← ended.2]; exact Walk.runSpentOut_hops h₁.trailed⟩
        · split at ended
          · rename_i s₂ late went
            simp only [Prod.mk.injEq, Option.some.injEq] at ended
            exact ⟨_, after, by rw [← ended.2]; exact (cfg.landed_hops _ w₁ route s₁).1 s₂ late went⟩
          · rename_i s₂ w₂ went
            obtain ⟨spend₂, trail₂, last₂⟩ := (cfg.landed_hops _ w₁ route s₁).2 s₂ w₂ went
            exact ih w₂ s₂ s' result (after.same spend₂ trail₂ last₂) ended

/-- An attempt of a task with a spend cap keeps to it: each launch on its trail began while
the task had spent less than its cap, and the attempt leaves the task at most `δ` past its
cap, when it began at most that far past it. -/
theorem runWithFailover_spends (cfg : RouterConfig) (outside : Nat → HopOutside) (spend : Spend)
    (runSpent : Bool) (cap δ : Cost) (s s' : RouterState) (result : AttemptResult) (capped : spend.cap = some cap)
    (start : spend.spent ≤ cap + δ)
    (costs : ∀ round route (sp : Spend) left, sp.remaining = some left →
      ((outside round).launch route sp).cost ≤ left + δ)
    (ended : cfg.runWithFailover outside spend runSpent s = (s', some result)) :
    spend.spent + result.cost ≤ cap + δ ∧
      ∀ i, i < result.hops.length → spend.spent + ((result.hops.take i).map (·.cost)).sum < cap := by
  have h : ({ spend := spend } : Walk).Spends spend cap δ := by
    refine ⟨capped, by simp, start, ?_, ?_, ?_⟩
    · intro i lt; simp at lt
    · intro r held; cases held
    · intro _; rfl
  unfold runWithFailover at ended
  revert ended
  cases walked : cfg.walk outside cfg.rounds { spend := spend } s with
  | mk s₁ r =>
    intro ended
    cases r with
    | none => simp at ended
    | some r =>
      simp only [Option.map_some, Prod.mk.injEq, Option.some.injEq] at ended
      obtain ⟨v, hv, hops⟩ := cfg.walk_spends outside spend cap δ costs cfg.rounds { spend := spend } s s₁ r h walked
      rw [← ended.2, AttemptResult.afterRunSpend_cost, AttemptResult.afterRunSpend_hops,
        AttemptResult.afterSpend_cost, AttemptResult.afterSpend_hops]
      refine ⟨?_, ?_⟩
      · have := hv.within
        have := hv.spent_eq
        simp only [AttemptResult.cost, hops]
        unfold Cost at *; omega
      · rw [hops]; exact hv.begun

/-- Each launch of an attempt began while the task had spent less than its cap. -/
theorem runWithFailover_begun (cfg : RouterConfig) (outside : Nat → HopOutside) (spend : Spend)
    (runSpent : Bool) (cap δ : Cost) (s s' : RouterState) (result : AttemptResult) (capped : spend.cap = some cap)
    (start : spend.spent ≤ cap + δ)
    (costs : ∀ round route (sp : Spend) left, sp.remaining = some left →
      ((outside round).launch route sp).cost ≤ left + δ)
    (ended : cfg.runWithFailover outside spend runSpent s = (s', some result)) :
    ∀ i, i < result.hops.length → spend.spent + ((result.hops.take i).map (·.cost)).sum < cap :=
  (cfg.runWithFailover_spends outside spend runSpent cap δ s s' result capped start costs ended).2

/-- An attempt leaves the task at most `δ` past its spend cap. -/
theorem runWithFailover_spent (cfg : RouterConfig) (outside : Nat → HopOutside) (spend : Spend)
    (runSpent : Bool) (cap δ : Cost) (s s' : RouterState) (result : AttemptResult) (capped : spend.cap = some cap)
    (start : spend.spent ≤ cap + δ)
    (costs : ∀ round route (sp : Spend) left, sp.remaining = some left →
      ((outside round).launch route sp).cost ≤ left + δ)
    (ended : cfg.runWithFailover outside spend runSpent s = (s', some result)) :
    spend.spent + result.cost ≤ cap + δ :=
  (cfg.runWithFailover_spends outside spend runSpent cap δ s s' result capped start costs ended).1

/-- One attempt of a task among its attempts (`RetryingRunner.run`): the attempt numbered
`attempt` on the breaker and the task's spend, which it charges with what it cost; `runSpent`:
whether the run spent its run spend cap as each attempt ends. An attempt whose walk does not
end, which a chain with no two hops of one identity rules out (`runWithFailover_ends`), ends
`error` and is not retried. -/
def attemptOn (cfg : RouterConfig) (outside : Nat → Nat → HopOutside) (runSpent : Nat → Bool) (attempt : Nat)
    (surroundings : RouterState × Spend) : (RouterState × Spend) × AttemptResult :=
  let (s, spend) := surroundings
  match cfg.runWithFailover (outside attempt) spend (runSpent attempt) s with
  | (s, some result) => ((s, spend.charge result.cost), result)
  | (s, none) => ((s, spend), { ok := false, stop := "error", retryable := false })

end RouterConfig

namespace RetryConfig

/-- No fresh attempt follows one after which the task spent its cap. -/
theorem again_afterSpend (cfg : RetryConfig) (result : AttemptResult) (spend : Spend)
    (spent : (spend.charge result.cost).admits = false) : cfg.again (result.afterSpend spend) = false := by
  simp [again, AttemptResult.afterSpend, spent]

/-- No fresh attempt follows one after which the run spent its run spend cap. -/
theorem again_afterRunSpend (cfg : RetryConfig) (result : AttemptResult) :
    cfg.again (result.afterRunSpend true) = false := by
  simp [again, AttemptResult.afterRunSpend]

/-- What every attempt keeps of the surroundings, the attempts keep. -/
theorem attemptsFrom_keeps {σ : Type} (cfg : RetryConfig) (run : Nat → σ → σ × AttemptResult)
    (P : σ → Prop) (keeps : ∀ attempt x, P x → P (run attempt x).1) :
    ∀ (left attempt : Nat) (x : σ), P x → P (cfg.attemptsFrom run left attempt x).1 := by
  intro left
  induction left with
  | zero => intro attempt x held; simpa [attemptsFrom] using held
  | succ left ih =>
    intro attempt x held
    unfold attemptsFrom
    dsimp only
    split
    · exact keeps attempt x held
    · split
      · exact ih (attempt + 1) _ (keeps attempt x held)
      · exact keeps attempt x held

/-- The attempts of a task with a spend cap leave it at most `δ` past its cap, whatever their
launches give: each attempt begins with what the attempts before it spent, and each launch
costs at most `δ` past what the task may still spend as it begins. -/
theorem attempts_spent (cfg : RetryConfig) (router : RouterConfig) (outside : Nat → Nat → HopOutside)
    (runSpent : Nat → Bool) (cap δ : Cost) (s : RouterState) (overshoot : 0 ≤ δ) (positive : 0 ≤ cap)
    (costs : ∀ attempt round route (sp : Spend) left, sp.remaining = some left →
      ((outside attempt round).launch route sp).cost ≤ left + δ) :
    (cfg.attempts (router.attemptOn outside runSpent) (s, { cap := some cap })).1.2.spent ≤ cap + δ := by
  let P : RouterState × Spend → Prop := fun x => x.2.cap = some cap ∧ x.2.spent ≤ cap + δ
  have keeps : ∀ attempt x, P x → P (router.attemptOn outside runSpent attempt x).1 := by
    intro attempt x held
    obtain ⟨s, spend⟩ := x
    unfold RouterConfig.attemptOn
    dsimp only
    cases ran : router.runWithFailover (outside attempt) spend (runSpent attempt) s with
    | mk s' r =>
      cases r with
      | none => exact held
      | some r =>
        have := router.runWithFailover_spent (outside attempt) spend (runSpent attempt) cap δ s s' r held.1 held.2
          (costs attempt) ran
        refine ⟨by simpa using held.1, ?_⟩
        simp only [Spend.charge_spent]
        exact this
  exact (cfg.attemptsFrom_keeps _ P keeps _ 0 _ ⟨rfl, by simp; unfold Cost at *; omega⟩).2

/-- info: 'Contraagent.RetryConfig.attempts_spent' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms attempts_spent

end RetryConfig

end Contraagent
