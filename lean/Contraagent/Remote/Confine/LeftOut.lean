import Contraagent.Remote.Confine.Plan
import Contraagent.Backends.Launch.Fill

/-!
# What a kind's `read` leaves out, what a launch may list, and where a value's path leads

Of a plan that `compile` made, and of the paths of the worker's host a kind names:

* `Plan.leftOut_unread`: a path the kind's `read` leaves out (`excludedAt`: the nearest of its
  paths of the host above it leaves it out) is never readable: no mount shows it, a process may
  neither read nor write it, and the Landlock rules alone refuse both, whatever the mounts.
* `listing_leads`, `Plan.leftOut_listing`: a directory bubblewrap makes names only what lies on
  the way to a mount; in one the kind leaves out, only a path of its `read` shown again below it.
  A directory that can be listed (`Plan.lists`) gives its names alone: `Plan.leftOut_unread` and
  `Plan.unlisted_absent` keep what is not shown in it from being read.
* `throughNoLink_resolved`, `fill_resolved_within`: a placeholder's value never names a path
  outside its declared parent: the worker shows a path filled in from a template only when it
  passes through no symbolic link below the path of its `read` or `offer` that holds it, and then
  the path the host resolves it to lies under the declared parent as that offered path resolves.
-/

namespace Contraagent

theorem excludedAt_witness {es : List (Bool × HostPath)} {p : HostPath} (h : excludedAt es p = true) :
    ∃ e, (false, e) ∈ es ∧ e <+: p ∧ ∀ r, (true, r) ∈ es → r <+: p → ¬ e.length < r.length := by
  unfold excludedAt at h
  obtain ⟨⟨b, e⟩, mem, h⟩ := List.any_eq_true.mp h
  simp only [Bool.and_eq_true, Bool.not_eq_true', List.any_eq_false] at h
  obtain ⟨⟨nb, pre⟩, none⟩ := h
  cases b
  · refine ⟨e, mem, prefix_iff.mp pre, fun r rm rp lt => ?_⟩
    have := none (true, r) rm
    simp [prefix_iff.mpr rp, lt] at this
  · cases nb

theorem excludedAt_of {es : List (Bool × HostPath)} {p e : HostPath} (em : (false, e) ∈ es) (ep : e <+: p)
    (nearest : ∀ r, (true, r) ∈ es → r <+: p → ¬ e.length < r.length) : excludedAt es p = true := by
  unfold excludedAt
  refine List.any_eq_true.mpr ⟨(false, e), em, ?_⟩
  simp only [Bool.not_false, prefix_iff.mpr ep, Bool.true_and, Bool.not_eq_true', List.any_eq_false]
  rintro ⟨b, r⟩ rm
  cases b
  · simp
  · simp only [Bool.true_and, Bool.and_eq_true, decide_eq_true_eq, not_and]
    intro rp lt
    exact nearest r rm (prefix_iff.mp rp) lt

theorem mem_leftOut {i : ConfineInput} {e : HostPath} : e ∈ i.leftOut ↔ (false, e) ∈ i.readHost := by
  unfold ConfineInput.leftOut
  constructor
  · intro h
    obtain ⟨⟨b, e'⟩, mem, h⟩ := List.mem_filterMap.mp h
    cases b
    · simp only [Bool.false_eq_true, ↓reduceIte, Option.some.injEq] at h
      exact h ▸ mem
    · simp at h
  · intro h
    exact List.mem_filterMap.mpr ⟨(false, e), h, by simp⟩

theorem mem_shared {i : ConfineInput} {s : HostPath} : s ∈ i.shared ↔ s ∈ i.others ∨ s ∈ i.kindRead := by
  simp only [ConfineInput.shared, ConfineInput.others, List.mem_append]
  grind

namespace ConfineInput.Placed

variable {i : ConfineInput} (pl : i.Placed)
include pl

theorem other_left {s e : HostPath} (sm : s ∈ i.others) (em : e ∈ i.leftOut) : pathsApart s e = true :=
  pl.left (s, e) (List.mem_append_left _ (List.mem_flatMap.mpr ⟨s, sm, List.mem_map.mpr ⟨e, em, rfl⟩⟩))

theorem left_apart {e x : HostPath} (em : e ∈ i.leftOut) (xm : x ∈ [i.tmp] ++ i.own ++ i.entries) : pathsApart e x = true :=
  pl.left (e, x) (List.mem_append_right _ (List.mem_flatMap.mpr ⟨e, em, List.mem_map.mpr ⟨x, xm, rfl⟩⟩))

/-- No path of the worker's host that a plan shows, makes or keeps for the launch lies above a path
the kind's `read` leaves out: each shared path, the launch's own paths, `/tmp`, `/proc`, `/dev` and
the links. -/
theorem none_above {p : HostPath} (out : excludedAt i.readHost p = true) :
    (∀ s ∈ i.shared, ¬ s <+: p) ∧ (∀ x ∈ i.own, ¬ x <+: p) ∧ ¬ i.tmp <+: p ∧ ∀ x ∈ i.entries, ¬ x <+: p := by
  obtain ⟨e, em, ep, nearest⟩ := excludedAt_witness out
  have eLeft : e ∈ i.leftOut := mem_leftOut.mpr em
  have apartE : ∀ x ∈ [i.tmp] ++ i.own ++ i.entries, ¬ x <+: p := fun x xm xp =>
    apart_not_both (pl.left_apart eLeft xm) ep xp
  refine ⟨fun s sm sp => ?_, fun x xm => apartE x (by simp [xm]), apartE i.tmp (by simp),
    fun x xm => apartE x (by simp [xm])⟩
  rcases mem_shared.mp sm with other | kind
  · exact apart_not_both (pl.other_left other eLeft) sp ep
  · obtain ⟨notAbove, below⟩ := pl.kept s kind e eLeft
    rcases List.prefix_or_prefix_of_prefix sp ep with se | es
    · exact notAbove se
    · have kept := below es
      have : excludedAt i.readHost s = true :=
        excludedAt_of em es fun r rm rs lt => nearest r rm (rs.trans sp) lt
      rw [kept] at this
      cases this

end ConfineInput.Placed

/-- A path the kind's `read` leaves out is never readable: the confinement lets the launch read
nothing at it or under it, no mount shows it, a process may neither read nor write it, and the
Landlock rules alone refuse both, whatever the mounts. -/
theorem Plan.leftOut_unread {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl)
    {p : HostPath} (out : excludedAt i.readHost p = true) :
    i.reads p = false ∧ view pl.binds p = none ∧ (∀ w, pl.allows ⟨p, w⟩ = false) ∧
      ∀ w, layerAllows pl.rules ⟨p, w⟩ = false := by
  have placed := ConfineInput.placed (compile_ok ok).2.1
  obtain ⟨sharedNot, ownNot, tmpNot, entriesNot⟩ := placed.none_above out
  have reads : i.reads p = false := by
    rw [Bool.eq_false_iff]
    intro h
    obtain ⟨x, xm, xp⟩ := List.any_eq_true.mp h
    rcases List.mem_append.mp xm with s | o
    · exact sharedNot x s (prefix_iff.mp xp)
    · exact ownNot x o (prefix_iff.mp xp)
  obtain ⟨none, _⟩ := Plan.unlisted_absent ok reads tmpNot entriesNot
  refine ⟨reads, none, fun w => ?_, fun w => ?_⟩
  · rw [Bool.eq_false_iff]
    intro h
    have := Plan.allows_mount h
    simp [mountAllows, none] at this
  · obtain ⟨_, _, rfl⟩ := compile_ok ok
    rw [Bool.eq_false_iff]
    intro h
    simp only [layerAllows, ConfineInput.plan, ConfineInput.rules, List.any_eq_true, Bool.and_eq_true,
      List.mem_append, List.mem_map, List.mem_cons, List.not_mem_nil, or_false] at h
    obtain ⟨r, mem, cov, _⟩ := h
    have cov := prefix_iff.mp cov
    rcases mem with (((⟨s, sm, rfl⟩ | rfl) | ⟨a, _, rfl⟩) | rfl | rfl | rfl | rfl | rfl)
    · exact sharedNot s sm cov
    · exact ownNot _ (copy_own i) cov
    · exact ownNot _ (copy_own i) ((List.prefix_append _ _).trans cov)
    · exact ownNot _ (state_own i) cov
    · exact tmpNot cov
    · exact ownNot _ (socket_own i) cov
    · exact entriesNot _ (proc_entry i) cov
    · exact entriesNot _ (dev_entry i) cov

/-- A name a listing gives leads to a mount: the directory, then the name, is the path of a mount
or above it. -/
theorem listing_leads {binds : List Bind} {p : HostPath} {n : String} (mem : n ∈ listing binds p) :
    ∃ b ∈ binds, (p ++ [n]) <+: b.path := by
  obtain ⟨b, bm, h⟩ := List.mem_filterMap.mp mem
  refine ⟨b, bm, ?_⟩
  split at h
  · rename_i pre
    obtain ⟨t, e⟩ := prefix_iff.mp pre
    rw [← e] at h
    rw [List.getElem?_append_right (Nat.le_refl _), Nat.sub_self] at h
    cases t with
    | nil => cases h
    | cons x rest =>
      simp only [List.getElem?_cons_zero, Option.some.injEq] at h
      subst h
      rw [← e]
      exact ⟨rest, by simp⟩
  · cases h

/-- A directory bubblewrap makes in a place the kind's `read` leaves out names only paths of the
kind's `read` shown again below it: each name leads to a path the kind shows that is not left
out. -/
theorem Plan.leftOut_listing {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl)
    {p : HostPath} (out : excludedAt i.readHost p = true) {n : String} (mem : n ∈ listing pl.binds p) :
    ∃ k ∈ i.kindRead, (p ++ [n]) <+: k ∧ excludedAt i.readHost k = false := by
  have placed := ConfineInput.placed (compile_ok ok).2.1
  obtain ⟨e, em, ep, _⟩ := excludedAt_witness out
  have eLeft : e ∈ i.leftOut := mem_leftOut.mpr em
  obtain ⟨b, bm, nb⟩ := listing_leads mem
  have eb : e <+: b.path := ep.trans ((List.prefix_append _ _).trans nb)
  obtain ⟨_, _, rfl⟩ := compile_ok ok
  have fromOwn : ∀ x ∈ i.own, x <+: b.path → False := fun x xm xb =>
    apart_not_both (placed.left_apart eLeft (List.mem_append_left _ (List.mem_append_right _ xm))) eb xb
  have fromEntry : ∀ x ∈ i.entries, b.path = x → False := fun x xm bx =>
    apart_not_both (placed.left_apart eLeft (List.mem_append_right _ xm)) eb (by rw [bx]; exact List.prefix_refl _)
  rcases i.mem_binds bm with ⟨bp, _⟩ | ⟨bp, _⟩ | ⟨l, lm, bp, _⟩ | ⟨s, _⟩ | ⟨bp, _⟩ | ⟨w, _, bp, _⟩ | ⟨bp, _⟩ | ⟨bp, _⟩ |
    ⟨g, _, bp, _⟩ | ⟨m, _, bp, _⟩ | ⟨bp, _⟩
  · exact (fromEntry _ (proc_entry i) bp).elim
  · exact (fromEntry _ (dev_entry i) bp).elim
  · exact (fromEntry _ (link_entry lm) bp).elim
  · rcases mem_shared.mp s with other | kind
    · exact (apart_not_both (placed.other_left other eLeft) (List.prefix_refl _) eb).elim
    · exact ⟨b.path, kind, nb, (placed.kept _ kind e eLeft).2 eb⟩
  · exact (fromOwn _ (copy_own i) (bp ▸ List.prefix_refl _)).elim
  · exact (fromOwn _ (copy_own i) (bp ▸ List.prefix_append _ _)).elim
  · exact (fromOwn _ (state_own i) (bp ▸ List.prefix_refl _)).elim
  · exact (apart_not_both (placed.left_apart (x := i.tmp) eLeft (by simp)) eb (by rw [bp]; exact List.prefix_refl _)).elim
  · exact (fromOwn _ (copy_own i) (bp ▸ List.prefix_append _ _)).elim
  · exact (fromOwn _ (copy_own i) (bp ▸ List.prefix_append _ _)).elim
  · exact (fromOwn _ (socket_own i) (bp ▸ List.prefix_refl _)).elim

/-- What a path that passes through no link gives: its resolved path, which is, for each path of
the worker's `read` or `offer` that holds it as written, that path resolved followed by the rest
of it as written; and it names no `..`. -/
theorem throughNoLink_resolved {offered : List (HostPath × HostPath)} {written real r : HostPath}
    (h : throughNoLink offered written real = some r) :
    r = real ∧ ".." ∉ written ∧ (∃ o ∈ offered, o.1 <+: written) ∧
      ∀ o ∈ offered, o.1 <+: written → r = o.2 ++ written.drop o.1.length := by
  unfold throughNoLink at h
  simp only at h
  split at h
  · rename_i ok
    cases h
    simp only [Bool.and_eq_true, Bool.not_eq_true', List.isEmpty_eq_false_iff,
      List.all_eq_true, beq_iff_eq] at ok
    obtain ⟨⟨noUp, ne⟩, all⟩ := ok
    refine ⟨rfl, (fun up => by rw [List.contains_iff_mem.mpr up] at noUp; cases noUp), ?_, fun o om oh => (all o (List.mem_filter.mpr ⟨om, prefix_iff.mpr oh⟩)).symm⟩
    obtain ⟨o, om⟩ := List.exists_mem_of_ne_nil _ ne
    obtain ⟨om, oh⟩ := List.mem_filter.mp om
    exact ⟨o, om, prefix_iff.mp oh⟩
  · cases h

/-- A placeholder's value never names a path outside its declared parent, as the worker resolves
it: when a template's path, filled in for a task call, passes through no link below the paths of
the worker's `read` and `offer` that hold it, and one of them holds the template's declared parent
(as the check makes sure), the path the worker's host resolves it to lies under that declared
parent as the offered path resolves it. -/
theorem fill_resolved_within {v : Field → String} {t : Template} {p : HostPath} (filled : fillPath v t = some p)
    {offered : List (HostPath × HostPath)} {o : HostPath × HostPath} (om : o ∈ offered) (parent : o.1 <+: t.parent)
    {real r : HostPath} (shown : throughNoLink offered p real = some r) :
    (o.2 ++ t.parent.drop o.1.length) <+: r := by
  obtain ⟨_, _, _, each⟩ := throughNoLink_resolved shown
  obtain ⟨pre, _⟩ := fillPath_parent filled
  obtain ⟨rest, e⟩ := pre
  rw [each o om (parent.trans ⟨rest, e⟩), ← e]
  obtain ⟨mid, pe⟩ := parent
  rw [← pe, List.append_assoc, List.drop_left, List.drop_left, ← List.append_assoc]
  exact List.prefix_append _ _

/-- info: 'Contraagent.Plan.leftOut_unread' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Plan.leftOut_unread

/-- info: 'Contraagent.fill_resolved_within' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms fill_resolved_within

end Contraagent
