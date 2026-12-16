import Contraagent.Remote.Confine.Plan
import Contraagent.Remote.Confine.Assumptions

/-!
# A launch connects only to the names its plan lists

Of the egress's decision (`egress`), C5:

* `egress_listed`: the egress passes a request only for a name one of its names covers.
* `egress_refuses_local`: it passes a request only to the addresses it resolved the name to,
  at least one, none of which it refuses.
* `egress_never_local`: so never to a loopback or link-local address, nor to one of the host's.
* `Plan.egress_listed`: a launch's egress passes a request only for a name the confinement's
  `network`, the worker's or the route's covers.
* `egress_promise`: with the egress resolving names right (H4), a request passes only to an
  address that a listed name has, and never to one of the host's own, a loopback or a
  link-local address.
-/

namespace Contraagent

theorem egress_pass {names : List String} {own : List Address} {resolve : String → List Address} {ask : EgressAsk}
    {as : List Address} (h : egress names own resolve ask = .pass as) :
    ∃ name, ask.name? = some name ∧ (∃ n ∈ names, nameMatches n name = true) ∧ as = resolve name ∧ as ≠ [] ∧
      ∀ a ∈ as, a.isLocal own = false := by
  unfold egress at h
  split at h
  · cases h
  · rename_i name hn
    split at h
    · cases h
    · rename_i listed
      split at h
      · cases h
      · rename_i resolved
        split at h
        · cases h
        · rename_i far
          cases h
          refine ⟨name, hn, ?_, rfl, ?_, ?_⟩
          · simpa using listed
          · simpa using resolved
          · intro a mem
            simp only [List.any_eq_true, not_exists, not_and, Bool.not_eq_true] at far
            exact far a mem

/-- C5: the egress passes a request only for a name one of its names covers. -/
theorem egress_listed {names : List String} {own : List Address} {resolve : String → List Address} {ask : EgressAsk}
    {as : List Address} (h : egress names own resolve ask = .pass as) :
    ∃ name, ask.name? = some name ∧ ∃ n ∈ names, nameMatches n name = true := by
  obtain ⟨name, hn, listed, _⟩ := egress_pass h
  exact ⟨name, hn, listed⟩

/-- C5: the egress passes a request only to the addresses it resolved the name to, at least one,
and none it refuses. -/
theorem egress_refuses_local {names : List String} {own : List Address} {resolve : String → List Address}
    {ask : EgressAsk} {as : List Address} (h : egress names own resolve ask = .pass as) :
    as ≠ [] ∧ ∀ a ∈ as, a.isLocal own = false := by
  obtain ⟨_, _, _, _, ne, far⟩ := egress_pass h
  exact ⟨ne, far⟩

/-- An address the egress does not refuse is not one of `own`, not loopback, not link-local and
not unspecified, in IPv4 or IPv6. -/
theorem not_local {own : List Address} {a : Address} (h : a.isLocal own = false) :
    a ∉ own ∧ (∀ b c d, a ≠ .v4 [127, b, c, d]) ∧ (∀ c d, a ≠ .v4 [169, 254, c, d]) ∧
      (∀ b c d, a ≠ .v4 [0, b, c, d]) ∧ a ≠ .v6 [0, 0, 0, 0, 0, 0, 0, 1] ∧ a ≠ .v6 [0, 0, 0, 0, 0, 0, 0, 0] ∧
      (∀ b c d e f g h, a ≠ .v6 [0xfe80, b, c, d, e, f, g, h]) := by
  refine ⟨fun mem => ?_, fun b c d e => ?_, fun c d e => ?_, fun b c d e => ?_, fun e => ?_, fun e => ?_,
    fun b c d e f g k x => ?_⟩
  · simp [Address.isLocal, mem] at h
  all_goals subst_vars; simp [Address.isLocal, v4Local] at h

/-- C5: an address the egress passes is not one of `own`, loopback, link-local or unspecified. -/
theorem egress_never_local {names : List String} {own : List Address} {resolve : String → List Address}
    {ask : EgressAsk} {as : List Address} (h : egress names own resolve ask = .pass as) {a : Address} (mem : a ∈ as) :
    a ∉ own ∧ (∀ b c d, a ≠ .v4 [127, b, c, d]) ∧ (∀ c d, a ≠ .v4 [169, 254, c, d]) ∧
      (∀ b c d, a ≠ .v4 [0, b, c, d]) ∧ a ≠ .v6 [0, 0, 0, 0, 0, 0, 0, 1] ∧ a ≠ .v6 [0, 0, 0, 0, 0, 0, 0, 0] ∧
      (∀ b c d e f g h, a ≠ .v6 [0xfe80, b, c, d, e, f, g, h]) :=
  not_local ((egress_refuses_local h).2 a mem)

/-- C5: a launch's egress passes a request only for a name that the confinement's `network`, the
worker's `network` or the route's names cover. -/
theorem Plan.egress_listed {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl)
    {own : List Address} {resolve : String → List Address} {ask : EgressAsk} {as : List Address}
    (h : egress pl.names own resolve ask = .pass as) :
    ∃ name, ask.name? = some name ∧ ∃ n, (n ∈ i.network ∨ n ∈ i.workerNetwork ∨ n ∈ i.needs.names) ∧
      nameMatches n name = true := by
  obtain ⟨name, hn, n, mem, m⟩ := Contraagent.egress_listed h
  rw [(Plan.only_egress ok).2.2.2] at mem
  simp only [List.mem_append] at mem
  exact ⟨name, hn, n, by rcases mem with (a | b) | c <;> simp [*], m⟩

/-- C5: with the egress resolving names right (H4), a request passes only to an address that a
name the plan lists has, and never to an address of the host's, nor to a loopback, link-local
or unspecified one, whatever name it was asked for. -/
theorem egress_promise {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl)
    {own hostOwn : List Address} {resolve dns : String → List Address} (h4 : EgressResolves resolve dns own hostOwn)
    {ask : EgressAsk} {as : List Address} (h : egress pl.names own resolve ask = .pass as) :
    ∃ name, ask.name? = some name ∧
      (∃ n, (n ∈ i.network ∨ n ∈ i.workerNetwork ∨ n ∈ i.needs.names) ∧ nameMatches n name = true) ∧
      as ≠ [] ∧ ∀ a ∈ as, a ∈ dns name ∧ a ∉ hostOwn ∧ (∀ b c d, a ≠ .v4 [127, b, c, d]) ∧
        (∀ c d, a ≠ .v4 [169, 254, c, d]) ∧ a ≠ .v6 [0, 0, 0, 0, 0, 0, 0, 1] ∧
        (∀ b c d e f g h, a ≠ .v6 [0xfe80, b, c, d, e, f, g, h]) := by
  obtain ⟨name, hn, n, listed, m⟩ := Plan.egress_listed ok h
  obtain ⟨name', hn', _, eq, ne, far⟩ := egress_pass h
  rw [hn] at hn'
  cases hn'
  refine ⟨name, hn, ⟨n, listed, m⟩, ne, fun a mem => ?_⟩
  obtain ⟨notOwn, lo, ll, _, lo6, _, ll6⟩ := not_local (far a mem)
  exact ⟨h4.1 name a (eq ▸ mem), fun inHost => notOwn (h4.2 a inHost), lo, ll, lo6, ll6⟩

/-- info: 'Contraagent.egress_promise' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms egress_promise

end Contraagent
