import Contraagent.Remote.Confine.Plan
import Contraagent.Remote.Confine.Assumptions

/-!
# A launch connects only to the names its plan lists

Of the egress's decision (`egress`), C5:

* `egress_listed`: the egress passes a request only for a name and port an entry of its list
  allows.
* `egress_port`: an entry allows the port it names, or, when it names none, 443 for `CONNECT`
  and 80 for plain HTTP.
* `egress_refuses_addresses`: it passes a request only to the addresses it resolved the name
  to, at least one, none of which it refuses.
* `not_refused`, `egress_only_global`: so only to a global address that is not one of the
  host's, and, for an IPv6 address that carries an IPv4 one, only when that one is global and
  not the host's too.
* `refused_forms`, `refused_metadata`: loopback, unspecified, private, shared, link-local and
  unique-local addresses are refused, the clouds' metadata among them, also through an IPv4
  address written in IPv6 (mapped or NAT64).
* `Plan.egress_listed`: a launch's egress passes a request only for a name and port the
  confinement's `network`, the worker's or the route's allows.
* `egress_promise`: with the egress resolving names right (H4), a request passes only to an
  address that a listed name has, and never to one of the host's own nor to one that is not
  global.
-/

namespace Contraagent

theorem egress_pass {names : List String} {own : List Address} {resolve : String → List Address} {ask : EgressAsk}
    {as : List Address} (h : egress names own resolve ask = .pass as) :
    ∃ name, ask.name? = some name ∧ (∃ n ∈ names, entryAllows n ask name = true) ∧ as = resolve name ∧ as ≠ [] ∧
      ∀ a ∈ as, refusedAddress own a = false := by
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

/-- C5: the egress passes a request only for a name and port an entry of its list allows. -/
theorem egress_listed {names : List String} {own : List Address} {resolve : String → List Address} {ask : EgressAsk}
    {as : List Address} (h : egress names own resolve ask = .pass as) :
    ∃ name, ask.name? = some name ∧ ∃ n ∈ names, entryAllows n ask name = true := by
  obtain ⟨name, hn, listed, _⟩ := egress_pass h
  exact ⟨name, hn, listed⟩

/-- C5: an entry lets a request through only for a name it covers and at the port it names, or,
when it names none, at 443 for `CONNECT` and 80 for plain HTTP. -/
theorem egress_port {names : List String} {own : List Address} {resolve : String → List Address} {ask : EgressAsk}
    {as : List Address} (h : egress names own resolve ask = .pass as) :
    ∃ name, ask.name? = some name ∧ ∃ n ∈ names, nameMatches (splitEntry n).1 name = true ∧
      ((splitEntry n).2 = some ask.port ∨
        ((splitEntry n).2 = none ∧ ∀ p, (ask = .connect name p → p = 443) ∧ (ask = .http name p → p = 80))) := by
  obtain ⟨name, hn, n, mem, allows⟩ := egress_listed h
  refine ⟨name, hn, n, mem, ?_⟩
  unfold entryAllows at allows
  simp only [Bool.and_eq_true, beq_iff_eq] at allows
  refine ⟨allows.1, ?_⟩
  cases e : (splitEntry n).2 with
  | some q => rw [e] at allows; exact .inl (by simpa using allows.2.symm)
  | none =>
    rw [e] at allows
    refine .inr ⟨rfl, fun p => ⟨fun c => ?_, fun c => ?_⟩⟩ <;> subst c <;> simpa [EgressAsk.port, EgressAsk.usualPort] using allows.2

/-- C5: the egress passes a request only to the addresses it resolved the name to, at least one,
and none it refuses. -/
theorem egress_refuses_addresses {names : List String} {own : List Address} {resolve : String → List Address}
    {ask : EgressAsk} {as : List Address} (h : egress names own resolve ask = .pass as) :
    as ≠ [] ∧ ∀ a ∈ as, refusedAddress own a = false := by
  obtain ⟨_, _, _, _, ne, far⟩ := egress_pass h
  exact ⟨ne, far⟩

/-- An address the egress does not refuse is not one of `own`; an IPv4 one is global; an IPv6
one that carries an IPv4 address carries a global one that is not one of `own`; and any other
IPv6 one is global. -/
theorem not_refused {own : List Address} {a : Address} (h : refusedAddress own a = false) :
    a ∉ own ∧ (∀ v, a.embedded = some v → Address.v4 v ∉ own ∧ v4Global v = true) ∧
      (a.embedded = none → (∀ o, a = .v4 o → v4Global o = true) ∧ ∀ g, a = .v6 g → v6Global g = true) := by
  unfold refusedAddress at h
  simp only [Bool.or_eq_false_iff] at h
  obtain ⟨notOwn, rest⟩ := h
  refine ⟨fun mem => by simp [mem] at notOwn, fun v e => ?_, fun e => ⟨fun o ea => ?_, fun g ea => ?_⟩⟩
  · rw [e] at rest
    simp only [Bool.or_eq_false_iff, Bool.not_eq_eq_eq_not, Bool.not_false] at rest
    exact ⟨fun mem => by simp [mem] at rest, rest.2⟩
  · subst ea
    rw [e] at rest
    simpa using rest
  · subst ea
    rw [e] at rest
    simpa using rest


theorem partsValue_four {a b c d v : Nat} (h : partsValue 256 4 [a, b, c, d] = some v) :
    b < 256 ∧ c < 256 ∧ d < 256 ∧ v = ((a * 256 + b) * 256 + c) * 256 + d := by
  unfold partsValue at h
  split at h
  · rename_i ok
    simp at h ok
    omega
  · cases h

theorem partsValue_eight {a b c d e f g k v : Nat} (h : partsValue 0x10000 8 [a, b, c, d, e, f, g, k] = some v) :
    v = ((((((a * 0x10000 + b) * 0x10000 + c) * 0x10000 + d) * 0x10000 + e) * 0x10000 + f) * 0x10000 + g) * 0x10000 + k := by
  unfold partsValue at h
  split at h
  · simp at h; omega
  · cases h

theorem v4Global_in {o : List Nat} {net : List Nat × Nat} (mem : net ∈ v4NotGlobal)
    (h : ∀ v, partsValue 256 4 o = some v → inNetwork 256 4 32 v net = true) : v4Global o = false := by
  unfold v4Global
  split
  · rename_i v e
    simp only [Bool.not_eq_false', List.any_eq_true]
    exact ⟨net, mem, h v e⟩
  · rfl

theorem v6Global_outside {g : List Nat}
    (h : ∀ v, partsValue 0x10000 8 g = some v → inNetwork 0x10000 8 128 v ([0x2000, 0, 0, 0, 0, 0, 0, 0], 3) = false) :
    v6Global g = false := by
  unfold v6Global
  split
  · rename_i v e
    rw [h v e]
    rfl
  · rfl

theorem v4Global_of_prefix {a b c d : Nat} {net : List Nat × Nat} {start : Nat} (mem : net ∈ v4NotGlobal)
    (hs : partsValue 256 4 net.1 = some start)
    (h : ∀ v, b < 256 → c < 256 → d < 256 → v = ((a * 256 + b) * 256 + c) * 256 + d →
      v / 2 ^ (32 - net.2) = start / 2 ^ (32 - net.2)) :
    v4Global [a, b, c, d] = false :=
  v4Global_in mem fun v e => by
    obtain ⟨hb, hc, hd, ev⟩ := partsValue_four e
    simp only [inNetwork, hs, beq_iff_eq]
    exact h v hb hc hd ev

theorem refused_of_v4 {own : List Address} {o : List Nat} (h : v4Global o = false) :
    refusedAddress own (.v4 o) = true := by
  simp [refusedAddress, Address.embedded, h]

theorem refused_of_v6 {own : List Address} {g : List Nat} (none : (Address.v6 g).embedded = none)
    (h : v6Global g = false) : refusedAddress own (.v6 g) = true := by
  unfold refusedAddress
  rw [none]
  simp [h]

theorem refused_of_embedded {own : List Address} {a : Address} {v : List Nat} (e : a.embedded = some v)
    (h : v4Global v = false) : refusedAddress own a = true := by
  unfold refusedAddress
  rw [e]
  simp [h]

theorem refused_of_none {own : List Address} {a : Address} (h : refusedAddress [] a = true) :
    refusedAddress own a = true := by
  unfold refusedAddress at h ⊢
  generalize a.embedded = em at h ⊢
  cases em <;> cases a <;> simp_all

/-- C5: an address the egress passes is not one of `own`, and is global, or carries a global
IPv4 address that is not one of `own`. -/
theorem egress_only_global {names : List String} {own : List Address} {resolve : String → List Address}
    {ask : EgressAsk} {as : List Address} (h : egress names own resolve ask = .pass as) {a : Address} (mem : a ∈ as) :
    a ∉ own ∧ (∀ v, a.embedded = some v → Address.v4 v ∉ own ∧ v4Global v = true) ∧
      (a.embedded = none → (∀ o, a = .v4 o → v4Global o = true) ∧ ∀ g, a = .v6 g → v6Global g = true) :=
  not_refused ((egress_refuses_addresses h).2 a mem)

theorem v4_unspecified (b c d : Nat) : v4Global [0, b, c, d] = false :=
  v4Global_of_prefix (net := ([0, 0, 0, 0], 8)) (start := 0) (by decide) rfl fun v _ _ _ e => by
    subst e; simp only [Nat.reducePow, Nat.reduceSub]; omega

theorem v4_loopback (b c d : Nat) : v4Global [127, b, c, d] = false :=
  v4Global_of_prefix (net := ([127, 0, 0, 0], 8)) (start := 2130706432) (by decide) rfl fun v _ _ _ e => by
    subst e; simp only [Nat.reducePow, Nat.reduceSub]; omega

theorem v4_private (b c d : Nat) : v4Global [10, b, c, d] = false :=
  v4Global_of_prefix (net := ([10, 0, 0, 0], 8)) (start := 167772160) (by decide) rfl fun v _ _ _ e => by
    subst e; simp only [Nat.reducePow, Nat.reduceSub]; omega

theorem v4_link_local (c d : Nat) : v4Global [169, 254, c, d] = false :=
  v4Global_of_prefix (net := ([169, 254, 0, 0], 16)) (start := 2851995648) (by decide) rfl fun v _ _ _ e => by
    subst e; simp only [Nat.reducePow, Nat.reduceSub]; omega

theorem v4_shared {b : Nat} (c d : Nat) (lo : 64 ≤ b) (hi : b < 128) : v4Global [100, b, c, d] = false :=
  v4Global_of_prefix (net := ([100, 64, 0, 0], 10)) (start := 1681915904) (by decide) rfl fun v _ _ _ e => by
    subst e; simp only [Nat.reducePow, Nat.reduceSub]; omega

theorem v6_outside {g : List Nat} (h : ∀ v, partsValue 0x10000 8 g = some v → v / 2 ^ 125 ≠ 1) : v6Global g = false :=
  v6Global_outside fun v e => by
    simp only [inNetwork, show partsValue 0x10000 8 [0x2000, 0, 0, 0, 0, 0, 0, 0] = some (0x2000 * 2 ^ 112) from rfl,
      beq_eq_false_iff_ne, ne_eq, Nat.reduceSub]
    have := h v e
    omega

/-- Loopback, unspecified, private (`10.0.0.0/8`), shared (`100.64.0.0/10`) and link-local IPv4
addresses are refused, and IPv6 loopback, unspecified, link-local and unique-local ones, and an
IPv4 loopback or link-local address written in IPv6 (mapped or NAT64), whatever `own` holds. -/
theorem refused_forms (own : List Address) (b c d e f g k : Nat) :
    refusedAddress own (.v4 [127, b, c, d]) = true ∧ refusedAddress own (.v4 [0, b, c, d]) = true ∧
      refusedAddress own (.v4 [10, b, c, d]) = true ∧ refusedAddress own (.v4 [169, 254, c, d]) = true ∧
      (64 ≤ b → b < 128 → refusedAddress own (.v4 [100, b, c, d]) = true) ∧
      refusedAddress own (.v6 [0, 0, 0, 0, 0, 0, 0, 1]) = true ∧ refusedAddress own (.v6 [0, 0, 0, 0, 0, 0, 0, 0]) = true ∧
      refusedAddress own (.v6 [0xfe80, b, c, d, e, f, g, k]) = true ∧
      (0xfc00 ≤ b → b < 0xfe00 → refusedAddress own (.v6 [b, c, d, e, f, g, k, 0]) = true) ∧
      refusedAddress own (.v6 [0, 0, 0, 0, 0, 0xffff, 0x7f00, k]) = true ∧
      refusedAddress own (.v6 [0, 0, 0, 0, 0, 0xffff, 0xa9fe, k]) = true ∧
      refusedAddress own (.v6 [0x64, 0xff9b, 0, 0, 0, 0, 0x7f00, k]) = true ∧
      refusedAddress own (.v6 [0x64, 0xff9b, 0, 0, 0, 0, 0xa9fe, k]) = true := by
  refine ⟨refused_of_v4 (v4_loopback b c d), refused_of_v4 (v4_unspecified b c d), refused_of_v4 (v4_private b c d),
    refused_of_v4 (v4_link_local c d), fun lo hi => refused_of_v4 (v4_shared c d lo hi), refused_of_none (by decide),
    refused_of_none (by decide), refused_of_v6 rfl (v6_outside fun v e' => ?_), fun lo hi => refused_of_v6 ?_ (v6_outside fun v e' => ?_),
    refused_of_embedded (v := [127, 0, k / 256, k % 256]) rfl (v4_loopback _ _ _),
    refused_of_embedded (v := [169, 254, k / 256, k % 256]) rfl (v4_link_local _ _),
    refused_of_embedded (v := [127, 0, k / 256, k % 256]) rfl (v4_loopback _ _ _),
    refused_of_embedded (v := [169, 254, k / 256, k % 256]) rfl (v4_link_local _ _)⟩
  · have := partsValue_eight e'
    omega
  · unfold Address.embedded
    split <;> simp_all <;> omega
  · have := partsValue_eight e'
    omega

/-- The clouds' metadata addresses are refused, whatever `own` holds: `169.254.169.254` (and
written in IPv6, mapped or through NAT64), AWS's `fd00:ec2::254` and Alibaba Cloud's
`100.100.100.200`. -/
theorem refused_metadata (own : List Address) :
    refusedAddress own (.v4 [169, 254, 169, 254]) = true ∧ refusedAddress own (.v6 [0xfd00, 0xec2, 0, 0, 0, 0, 0, 0x254]) = true ∧
      refusedAddress own (.v4 [100, 100, 100, 200]) = true ∧
      refusedAddress own (.v6 [0, 0, 0, 0, 0, 0xffff, 0xa9fe, 0xa9fe]) = true ∧
      refusedAddress own (.v6 [0x64, 0xff9b, 0, 0, 0, 0, 0xa9fe, 0xa9fe]) = true :=
  ⟨refused_of_none (by decide), refused_of_none (by decide), refused_of_none (by decide), refused_of_none (by decide),
    refused_of_none (by decide)⟩

/-- C5: a launch's egress passes a request only for a name and port that an entry of the
confinement's `network`, the worker's `network` or the route's names allows. -/
theorem Plan.egress_listed {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl)
    {own : List Address} {resolve : String → List Address} {ask : EgressAsk} {as : List Address}
    (h : egress pl.names own resolve ask = .pass as) :
    ∃ name, ask.name? = some name ∧ ∃ n, (n ∈ i.network ∨ n ∈ i.workerNetwork ∨ n ∈ i.needs.names) ∧
      entryAllows n ask name = true := by
  obtain ⟨name, hn, n, mem, m⟩ := Contraagent.egress_listed h
  rw [(Plan.only_egress ok).2.2.2] at mem
  simp only [List.mem_append] at mem
  exact ⟨name, hn, n, by rcases mem with (a | b) | c <;> simp [*], m⟩

/-- C5: with the egress resolving names right (H4), a request passes only to an address that a
name the plan lists has, and never to an address of the host's, nor to one that is not global
(`refusedAddress []`: loopback, link-local and the rest of `refused_forms`), whatever name it
was asked for. -/
theorem egress_promise {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl)
    {own hostOwn : List Address} {resolve dns : String → List Address} (h4 : EgressResolves resolve dns own hostOwn)
    {ask : EgressAsk} {as : List Address} (h : egress pl.names own resolve ask = .pass as) :
    ∃ name, ask.name? = some name ∧
      (∃ n, (n ∈ i.network ∨ n ∈ i.workerNetwork ∨ n ∈ i.needs.names) ∧ entryAllows n ask name = true) ∧
      as ≠ [] ∧ ∀ a ∈ as, a ∈ dns name ∧ a ∉ hostOwn ∧ refusedAddress [] a = false ∧
        (∀ b c d, a ≠ .v4 [127, b, c, d]) ∧ (∀ c d, a ≠ .v4 [169, 254, c, d]) ∧
        a ≠ .v6 [0, 0, 0, 0, 0, 0, 0, 1] ∧ (∀ b c d e f g k, a ≠ .v6 [0xfe80, b, c, d, e, f, g, k]) := by
  obtain ⟨name, hn, n, listed, m⟩ := Plan.egress_listed ok h
  obtain ⟨name', hn', _, eq, ne, far⟩ := egress_pass h
  rw [hn] at hn'
  cases hn'
  refine ⟨name, hn, ⟨n, listed, m⟩, ne, fun a mem => ?_⟩
  have kept := far a mem
  have global : refusedAddress [] a = false := by
    cases r : refusedAddress [] a
    · rfl
    · rw [refused_of_none r] at kept; cases kept
  have notOwn := (not_refused kept).1
  have never : ∀ x, refusedAddress [] x = true → a ≠ x := fun x r e => by rw [e, r] at global; cases global
  refine ⟨h4.1 name a (eq ▸ mem), fun inHost => notOwn (h4.2 a inHost), global, fun b c d => never _ ?_,
    fun c d => never _ ?_, never _ ?_, fun b c d e f g k => never _ ?_⟩
  · exact (refused_forms [] b c d 0 0 0 0).1
  · exact (refused_forms [] 0 c d 0 0 0 0).2.2.2.1
  · exact (refused_forms [] 0 0 0 0 0 0 0).2.2.2.2.2.1
  · exact (refused_forms [] b c d e f g k).2.2.2.2.2.2.2.1

/-- info: 'Contraagent.egress_promise' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms egress_promise

end Contraagent
