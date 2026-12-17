import Contraagent.Remote.Confine.Plan
import Contraagent.Remote.Confine.Assumptions

/-!
# A worker confines only once its canary passed

Of the canary's verdict (`Hello.why`) and of `prepare`:

* `Hello.confines_iff`: a worker confines exactly when it runs Linux, found bubblewrap not
  setuid, does not run as root, and every item of the canary passed.
* `Hello.root_iff`: a worker on Linux with bubblewrap that runs as root gives that as why it
  does not confine, and only such a worker does.
* `Hello.unknown_fails`: an item with no outcome, or with one not expected (an errno not known,
  a time-out), fails the canary.
* `prepare_ok`, `prepare_after_canary` (C1, the worker's part): a worker prepares a confined
  launch only when its canary passed, and, as installed (H6), only when the canary did pass.
* `prepare_complete`: a worker whose canary passed prepares every launch whose paths are placed.
* `canary_covers` (C8): the canary's plan uses every kind of rule a plan can use, and the
  canary has an item for each.
-/

namespace Contraagent

theorem Probe.passes_iff {seen : List (Nat × String)} {pr : Probe} :
    pr.passes seen = true ↔ ∃ o, seen.lookup pr.item = some o ∧ o ∈ pr.expected := by
  unfold Probe.passes
  split
  · rename_i o h
    simp [h]
  · rename_i h
    simp [h]

/-- A worker confines exactly when it runs Linux, found bubblewrap not setuid, does not run as
root, and every item of its canary passed. -/
theorem Hello.confines_iff (h : Hello) :
    h.confines = true ↔
      h.os = "linux" ∧ h.bwrap = .found ∧ h.root = false ∧ ∀ pr ∈ probes, pr.passes h.canary = true := by
  unfold Hello.confines Hello.why
  by_cases os : h.os = "linux"
  · by_cases bw : h.bwrap = .found
    · cases root : h.root
      · simp only [os, bw, bne_self_eq_false, Bool.false_eq_true, ↓reduceIte, Option.isNone_map,
          Option.isNone_iff_eq_none, List.find?_eq_none, Bool.not_eq_true', true_and]
        constructor
        · intro all pr mem
          have := all pr mem
          simpa using this
        · intro all pr mem
          simp [all pr mem]
      · simp [os, bw]
    · simp [os, bw]
  · simp [os]

/-- A worker gives running as root as why it does not confine exactly when it runs Linux, found
bubblewrap not setuid, and runs as root: such a worker confines no launch. -/
theorem Hello.root_iff (h : Hello) :
    h.why = some .root ↔ h.os = "linux" ∧ h.bwrap = .found ∧ h.root = true := by
  unfold Hello.why
  by_cases os : h.os = "linux"
  · by_cases bw : h.bwrap = .found
    · cases root : h.root
      · simp only [os, bw, bne_self_eq_false, Bool.false_eq_true, ↓reduceIte, and_false, iff_false]
        intro e
        obtain ⟨pr, _, eq⟩ := Option.map_eq_some_iff.mp e
        cases eq
      · simp [os, bw]
    · simp [os, bw]
  · simp [os]

/-- A worker that runs as root confines no launch. -/
theorem Hello.root_unconfining {h : Hello} (root : h.root = true) : h.confines = false := by
  rw [Bool.eq_false_iff]
  intro c
  have := ((Hello.confines_iff h).mp c).2.2.1
  rw [root] at this
  cases this

/-- An item with no outcome, or with an outcome it does not expect, fails the canary: the worker
then does not confine. -/
theorem Hello.unknown_fails (h : Hello) {pr : Probe} (mem : pr ∈ probes)
    (unknown : h.canary.lookup pr.item = none ∨ ∃ o, h.canary.lookup pr.item = some o ∧ o ∉ pr.expected) :
    h.confines = false := by
  rw [Bool.eq_false_iff]
  intro c
  have := ((Hello.confines_iff h).mp c).2.2.2 pr mem
  obtain ⟨o, look, exp⟩ := Probe.passes_iff.mp this
  rcases unknown with n | ⟨o', look', nexp⟩
  · rw [n] at look; cases look
  · rw [look'] at look; cases look; exact nexp exp

/-- A worker that confines measured every mechanism. -/
theorem Hello.confines_features {h : Hello} (c : h.confines = true) (m : Mechanism) : m ∈ h.features := by
  obtain ⟨os, bw, _, all⟩ := (Hello.confines_iff h).mp c
  simp only [Hello.features, os, bw, beq_self_eq_true, Bool.and_self, ↓reduceIte, List.mem_filter,
    List.all_eq_true, Bool.or_eq_true, bne_iff_ne, ne_eq]
  exact ⟨Mechanism.mem_all m, fun pr mem => .inr (all pr mem)⟩

/-- C1, the worker's part: a worker prepares a confined launch only when its canary passed, and
with the plan `compile` makes of what it measured. -/
theorem prepare_ok {hello : Hello} {i : ConfineInput} {pl : Plan} (h : prepare hello i = .ok pl) :
    hello.confines = true ∧ compile hello.features i = .ok pl := by
  unfold prepare at h
  split at h
  · cases h
  · rename_i none_why
    split at h
    · rename_i pl' c
      cases h
      exact ⟨by simp [Hello.confines, none_why], c⟩
    · cases h

/-- C1, the worker's part: a worker that runs as installed (H6) prepares a confined launch only
when its host runs Linux, bubblewrap is found not setuid, the worker does not run as root, and
every item of its canary passed. -/
theorem prepare_after_canary {hello seen : Hello} {i : ConfineInput} {pl : Plan} (h6 : WorkerAsInstalled hello seen)
    (h : prepare hello i = .ok pl) :
    seen.os = "linux" ∧ seen.bwrap = .found ∧ seen.root = false ∧ ∀ pr ∈ probes, pr.passes seen.canary = true := by
  rw [← h6]
  exact (Hello.confines_iff hello).mp (prepare_ok h).1

/-- A worker whose canary passed prepares every launch whose paths are placed. -/
theorem prepare_complete {hello : Hello} (c : hello.confines = true) {i : ConfineInput} (placed : i.misplaced = none) :
    prepare hello i = .ok i.plan := by
  have none_why : hello.why = none := by simpa [Hello.confines] using c
  have := compile_complete (Hello.confines_features c) placed
  simp [prepare, none_why, this]

/-- C8: the canary's plan uses every kind of rule (and so each a plan can use), and the canary
has an item for each kind. -/
theorem canary_covers {f : List Mechanism} {i : ConfineInput} {tree : HostPath} {cpl : Plan}
    (ok : compile f (i.canary tree) = .ok cpl) (k : RuleKind) :
    k ∈ (cpl.probe (i.copy ++ ["l"]) (tree ++ ["p"])).kinds ∧ ∀ n ∈ k.items, ∃ pr ∈ probes, pr.item = n := by
  obtain ⟨_, _, rfl⟩ := compile_ok ok
  refine ⟨?_, ?_⟩
  · have ro : (((i.canary tree).plan.probe (i.copy ++ ["l"]) (tree ++ ["p"])).binds.any (·.mode.readOnlyMount)) = true :=
      List.any_eq_true.mpr ⟨⟨i.copy, .readOnly⟩, by
        simp [Plan.probe, ConfineInput.plan, ConfineInput.binds, ConfineInput.canary], rfl⟩
    have rw' : (((i.canary tree).plan.probe (i.copy ++ ["l"]) (tree ++ ["p"])).binds.any (·.mode == .writable)) = true :=
      List.any_eq_true.mpr ⟨⟨i.state, .writable⟩, by
        simp [Plan.probe, ConfineInput.plan, ConfineInput.binds, ConfineInput.canary], rfl⟩
    have fr : (((i.canary tree).plan.probe (i.copy ++ ["l"]) (tree ++ ["p"])).binds.any (·.mode == .fresh)) = true :=
      List.any_eq_true.mpr ⟨⟨i.tmp, .fresh⟩, by
        simp [Plan.probe, ConfineInput.plan, ConfineInput.binds, ConfineInput.canary], rfl⟩
    have eg : (((i.canary tree).plan.probe (i.copy ++ ["l"]) (tree ++ ["p"])).binds.any (·.mode == .egress)) = true :=
      List.any_eq_true.mpr ⟨⟨i.socket, .egress⟩, by
        simp [Plan.probe, ConfineInput.plan, ConfineInput.binds, ConfineInput.canary], rfl⟩
    have rb : (((i.canary tree).plan.probe (i.copy ++ ["l"]) (tree ++ ["p"])).binds.any (fun b => b.mode == .readOnly &&
        ((i.canary tree).plan.probe (i.copy ++ ["l"]) (tree ++ ["p"])).binds.any (fun w => w.mode == .writable && w.path.isPrefixOf b.path))) = true := by
      refine List.any_eq_true.mpr ⟨⟨i.copy ++ ["w", "r"], .readOnly⟩, by
        simp [Plan.probe, ConfineInput.plan, ConfineInput.binds, ConfineInput.canary], ?_⟩
      simp only [beq_self_eq_true, Bool.true_and]
      refine List.any_eq_true.mpr ⟨⟨i.copy ++ ["w"], .writable⟩, by
        simp [Plan.probe, ConfineInput.plan, ConfineInput.binds, ConfineInput.canary, ConfineInput.areas], ?_⟩
      simp only [beq_self_eq_true, Bool.true_and]
      exact prefix_iff.mpr ((List.prefix_append_right_inj i.copy).mpr (by decide))
    have ll : ((i.canary tree).plan.probe (i.copy ++ ["l"]) (tree ++ ["p"])).rules.isEmpty = false := by
      simp [Plan.probe, ConfineInput.plan, ConfineInput.rules]
    have sc : ((i.canary tree).plan.probe (i.copy ++ ["l"]) (tree ++ ["p"])).seccomp.isEmpty = false := by
      simp [Plan.probe, ConfineInput.plan, refusedCalls]
    have ls : ((i.canary tree).plan.probe (i.copy ++ ["l"]) (tree ++ ["p"])).rules.any (·.right == .list) = true :=
      List.any_eq_true.mpr ⟨⟨tree, .list⟩, by
        simp [Plan.probe, ConfineInput.plan, ConfineInput.rules, ConfineInput.canary], rfl⟩
    cases k <;> simp only [Plan.kinds, ro, rw', fr, eg, rb, ll, sc, ls] <;> decide
  · cases k <;> decide

/-- info: 'Contraagent.prepare_after_canary' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms prepare_after_canary

end Contraagent
