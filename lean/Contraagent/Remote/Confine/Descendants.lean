import Contraagent.Remote.Confine.Canary
import Contraagent.Remote.Confine.Egress

/-!
# Every process of a confined launch is confined alike

C6: the coding agent's subagents, its shell's commands, its MCP servers over stdio and its
hooks are processes of the launch, children of its first process. `Plan.descendants_within`:
what any of them reads or writes, and what a process outside does at its request, is what the
confinement permits; `Plan.descendants_connect`: what any of them connects to through the
egress is a name the plan lists. Both take the kernel's enforcement (H1), the mechanisms
measured (H2), no process outside acting for the launch (H3) and the mounts made (H5).
-/

namespace Contraagent

/-- C6: with the kernel enforcing the plan (H1), the mechanisms measured in force (H2), no
process outside acting for the launch (H3) and the mounts made as given (H5), every access a
process of a prepared launch makes, or that is made at its request, is one its confinement
permits. -/
theorem Plan.descendants_within {hello : Hello} {i : ConfineInput} {pl : Plan} (ok : prepare hello i = .ok pl)
    {child : List Mechanism} {kernel : Restriction → Access → Bool} {made : List Bind} {procs : List Restriction}
    {relays : Access → Bool} (h1 : KernelEnforces child kernel (pl.root made) procs)
    (h2 : MeasuredAsSeen hello child) (h3 : NoOutsideActs relays) (h5 : BwrapMounts pl made) {a : Access}
    (made_by : (∃ r ∈ procs, kernel r a = true) ∨ relays a = true) : i.permits a = true := by
  obtain ⟨_, compiled⟩ := prepare_ok ok
  have all : ∀ m, m ∈ child := fun m => h2 m ((compile_ok_sound compiled).1 m)
  obtain ⟨descends, enforces⟩ := h1 all
  rcases made_by with ⟨r, mem, k⟩ | relayed
  · have allowed := (descends r mem).allows.2.2.2 a (enforces r mem a k)
    unfold BwrapMounts at h5
    subst h5
    exact Plan.sound compiled allowed
  · rw [h3 a] at relayed
    cases relayed

/-- C6: every process of a launch connects through the same egress, by the names its plan lists:
a request it passes is for a name and port that an entry of the confinement's, the worker's or the
route's names allows. -/
theorem Plan.descendants_connect {hello : Hello} {i : ConfineInput} {pl : Plan} (ok : prepare hello i = .ok pl)
    {child : List Mechanism} {kernel : Restriction → Access → Bool} {made : List Bind} {procs : List Restriction}
    (h1 : KernelEnforces child kernel (pl.root made) procs) (h2 : MeasuredAsSeen hello child)
    {r : Restriction} (mem : r ∈ procs) {own : List Address} {resolve : String → List Address} {ask : EgressAsk}
    {as : List Address} (passed : egress r.names own resolve ask = .pass as) :
    ∃ name, ask.name? = some name ∧ ∃ n, (n ∈ i.network ∨ n ∈ i.workerNetwork ∨ n ∈ i.needs.names) ∧
      entryAllows n ask name = true := by
  obtain ⟨_, compiled⟩ := prepare_ok ok
  have all : ∀ m, m ∈ child := fun m => h2 m ((compile_ok_sound compiled).1 m)
  have names : r.names = pl.names := ((h1 all).1 r mem).allows.2.1
  rw [names] at passed
  exact Plan.egress_listed compiled passed

/-- info: 'Contraagent.Plan.descendants_within' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Plan.descendants_within

end Contraagent
