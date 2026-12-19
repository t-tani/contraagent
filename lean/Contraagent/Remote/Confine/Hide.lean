import Contraagent.Remote.Confine.Plan
import Contraagent.Remote.Confine.Assumptions
import Contraagent.Backends.Launch.Fill

/-!
# What a kind hides, what a launch may list, and where a value's path leads

Of a plan that `compile` made, and of the paths of the worker's host a kind names:

* `Plan.hide_never_shown`: a path the kind hides is never shown, whatever the values of the task
  call: no mount shows it, a process may neither read nor write it, and the Landlock rules alone
  refuse both. The rule is stated over the declaration's templates (`clearOfHide`): for any
  values, a path the kind shows as it is lies in no hidden path, and each hole is one the
  declaration made, a hidden path and the value of one field (`fillHoles_clear`). A value of the
  task call never decides whether a hidden path is shown.
* `Plan.hide_unread`: a path under a hidden one and in no hole is never readable either, by the
  mounts and by the Landlock rules alone (a rule that lets a process list a directory above it
  lets it read no file); `Plan.hide_shows_only_holes`: under a hidden path a launch reads only in
  its holes, each one entry of the hidden directory.
* `listing_leads`, `Plan.hide_listing`: a directory bubblewrap makes names only what lies on the
  way to a mount; in a hidden one, only a hole. Names are kept apart by the mounts: Landlock lets
  a process list beneath a directory it may list, hidden paths among them (`Plan.lists_beneath`).
* `Plan.hide_unread` also: no path of the host that names a hidden file is readable, by its
  device and inode as the worker observed it, with the kind's mounts made from the files the walk
  identified (H5), the worker's check clean (`apartByFile`, which gives H8: `apartByFile_apart`),
  each path below a shown one naming its file alone (H7), and no shown path being an alias the
  host made of something in a hidden path (H9).
* `throughNoLink_resolved`, `fill_resolved_within`: a placeholder's value never names a path
  outside its declared parent: the worker shows a path filled in from a template only when it
  passes through no symbolic link below the path of its `read` or `offer` that holds it, and then
  the path the host resolves it to lies under the declared parent as that offered path resolves.
-/

namespace Contraagent

theorem hiddenAt_witness {hide holes : List HostPath} {p : HostPath} (h : hiddenAt hide holes p = true) :
    (∃ e ∈ hide, e <+: p) ∧ ∀ o ∈ holes, ¬ o <+: p := by
  simp only [hiddenAt, Bool.and_eq_true, List.any_eq_true, Bool.not_eq_true', List.any_eq_false] at h
  obtain ⟨⟨e, em, ep⟩, unholed⟩ := h
  exact ⟨⟨e, em, prefix_iff.mp ep⟩, fun o om op => unholed o om (prefix_iff.mpr op)⟩

theorem hiddenAt_of {hide holes : List HostPath} {p e : HostPath} (em : e ∈ hide) (ep : e <+: p)
    (unholed : ∀ o ∈ holes, ¬ o <+: p) : hiddenAt hide holes p = true := by
  simp only [hiddenAt, Bool.and_eq_true, List.any_eq_true, Bool.not_eq_true', List.any_eq_false]
  exact ⟨⟨e, em, prefix_iff.mpr ep⟩, fun o om h => unholed o om (prefix_iff.mp h)⟩

/-- A path under a hidden one that is not hidden lies under a hole. -/
theorem holed_of {hide holes : List HostPath} {p e : HostPath} (em : e ∈ hide) (ep : e <+: p)
    (shown : hiddenAt hide holes p = false) : ∃ o ∈ holes, o <+: p :=
  Classical.byContradiction fun no => by
    have := hiddenAt_of em ep (fun o om op => no ⟨o, om, op⟩)
    rw [shown] at this
    cases this

theorem mem_shared {i : ConfineInput} {s : HostPath} : s ∈ i.shared ↔ s ∈ i.others ∨ s ∈ i.kindRead := by
  simp only [ConfineInput.shared, ConfineInput.others, List.mem_append]
  grind

namespace ConfineInput.Placed

variable {i : ConfineInput} (pl : i.Placed)
include pl

theorem other_hide {s e : HostPath} (sm : s ∈ i.others) (em : e ∈ i.hide) : pathsApart s e = true :=
  pl.hidden (s, e) (List.mem_append_left _ (List.mem_flatMap.mpr ⟨s, sm, List.mem_map.mpr ⟨e, em, rfl⟩⟩))

theorem hide_apart {e x : HostPath} (em : e ∈ i.hide) (xm : x ∈ [i.tmp] ++ i.own ++ i.entries) : pathsApart e x = true :=
  pl.hidden (e, x) (List.mem_append_right _ (List.mem_flatMap.mpr ⟨e, em, List.mem_map.mpr ⟨x, xm, rfl⟩⟩))

/-- Nothing a plan shows, makes or keeps for the launch lies above a path `p` under a hidden path
`e`, but a path the kind shows in a hole above `p`: no shared path but such a one, none of the
launch's own paths, not `/tmp`, `/proc`, `/dev` nor a link. -/
theorem none_above_hidden {e p : HostPath} (em : e ∈ i.hide) (ep : e <+: p) :
    (∀ s ∈ i.shared, s <+: p → ∃ o ∈ i.holes, o <+: p) ∧ (∀ x ∈ i.own, ¬ x <+: p) ∧ ¬ i.tmp <+: p ∧
      ∀ x ∈ i.entries, ¬ x <+: p := by
  have apartE : ∀ x ∈ [i.tmp] ++ i.own ++ i.entries, ¬ x <+: p := fun x xm xp =>
    apart_not_both (pl.hide_apart em xm) ep xp
  refine ⟨fun s sm sp => ?_, fun x xm => apartE x (by simp [xm]), apartE i.tmp (by simp),
    fun x xm => apartE x (by simp [xm])⟩
  rcases mem_shared.mp sm with other | kind
  · exact absurd (apart_not_both (pl.other_hide other em) sp ep) id
  · obtain ⟨notAbove, below⟩ := pl.kept s kind e em
    rcases List.prefix_or_prefix_of_prefix sp ep with se | es
    · exact absurd se notAbove
    · obtain ⟨o, om, os⟩ := holed_of em es (below es)
      exact ⟨o, om, os.trans sp⟩

end ConfineInput.Placed

/-- What a path under a hidden one and in no hole gives under a plan that is made: the
confinement lets the launch read nothing there, no mount shows it, a process may neither read nor
write it, and the Landlock rules alone refuse both. -/
theorem Plan.unread_of {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl)
    {e p : HostPath} (em : e ∈ i.hide) (ep : e <+: p) (unholed : ∀ o ∈ i.holes, ¬ o <+: p) :
    i.reads p = false ∧ view pl.binds p = none ∧ (∀ w, pl.allows ⟨p, w⟩ = false) ∧
      ∀ w, layerAllows pl.rules ⟨p, w⟩ = false := by
  have placed := ConfineInput.placed (compile_ok ok).2.1
  obtain ⟨sharedNot', ownNot, tmpNot, entriesNot⟩ := placed.none_above_hidden em ep
  have sharedNot : ∀ s ∈ i.shared, ¬ s <+: p := fun s sm sp => by
    obtain ⟨o, om, op⟩ := sharedNot' s sm sp
    exact unholed o om op
  have reads : i.reads p = false := by
    rw [Bool.eq_false_iff]
    intro h
    obtain ⟨x, xm, xp⟩ := List.any_eq_true.mp h
    rcases List.mem_append.mp xm with s | o
    · exact sharedNot x s (prefix_iff.mp xp)
    · exact ownNot x o (prefix_iff.mp xp)
  obtain ⟨noView, _⟩ := Plan.unlisted_absent ok reads tmpNot entriesNot
  refine ⟨reads, noView, fun w => ?_, fun w => ?_⟩
  · rw [Bool.eq_false_iff]
    intro h
    have := Plan.allows_mount h
    simp [mountAllows, noView] at this
  · obtain ⟨_, _, rfl⟩ := compile_ok ok
    rw [Bool.eq_false_iff]
    intro h
    simp only [layerAllows, ConfineInput.plan, ConfineInput.rules, List.any_eq_true, Bool.and_eq_true,
      List.mem_append, List.mem_map, List.mem_cons, List.not_mem_nil, or_false] at h
    obtain ⟨r, mem, cov, right⟩ := h
    have cov := prefix_iff.mp cov
    rcases mem with ((((⟨s, sm, rfl⟩ | rfl) | ⟨a, _, rfl⟩) | rfl | rfl | rfl | rfl | rfl) | ⟨_, _, rfl⟩)
    · exact sharedNot s sm cov
    · exact ownNot _ (copy_own i) cov
    · exact ownNot _ (copy_own i) ((List.prefix_append _ _).trans cov)
    · exact ownNot _ (state_own i) cov
    · exact tmpNot cov
    · exact ownNot _ (socket_own i) cov
    · exact entriesNot _ (proc_entry i) cov
    · exact entriesNot _ (dev_entry i) cov
    · cases right

/-- H8 of the worker's check: when `apartByFile` finds no path the plan shows whole that names a
hidden path's file, by the identities the worker observed (`file`), no path the plan shows whole,
and no directory above one but a hole's own hidden path, is a hidden path itself. -/
theorem apartByFile_apart {file : HostPath → Nat} {i : ConfineInput}
    (clean : apartByFile file i.hide i.holes (i.shared ++ i.own) = none) : ShownApartByFile file i := by
  intro s sm a as notHole h hm same
  have each := List.find?_eq_none.mp clean s sm
  simp only [Bool.or_eq_true, not_or, List.any_eq_true, Bool.and_eq_true, Bool.not_eq_true', beq_iff_eq,
    List.mem_range, not_exists, not_and] at each
  obtain ⟨rest, rfl⟩ := as
  have n_le : a.length < (a ++ rest).length + 1 := by simp; omega
  have takeA : (a ++ rest).take a.length = a := by simp
  have notH : (i.holes.contains (a ++ rest) && a.length + 1 == (a ++ rest).length) = false := by
    rw [Bool.eq_false_iff]
    intro both
    simp only [Bool.and_eq_true, List.contains_iff_mem, beq_iff_eq] at both
    exact notHole both
  exact each.1 a.length n_le notH h hm (by rw [takeA]; exact same)

/-- A path the kind hides, and any path under it in no hole, is never readable: the confinement
lets the launch read nothing there, no mount shows it, a process may neither read nor write it,
and the Landlock rules alone refuse both. A rule that lets a process list a directory above it
lets it read no file there. Nor is any other path of the host that names a hidden file readable,
`file` being the device and inode the worker observed, which the kind's mounts show (H5): the
worker's check found no shown path that is a hidden path (`apartByFile`, so H8), each path below
a shown one names its file alone (H7), and no shown path is an alias the host made of something
in a hidden path (H9). -/
theorem Plan.hide_unread {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl)
    {file : HostPath → Nat} (h7 : OnePathPerFile file i) (h9 : NoHiddenAlias file i)
    (clean : apartByFile file i.hide i.holes (i.shared ++ i.own) = none)
    {p : HostPath} (hid : hiddenAt i.hide i.holes p = true) :
    (i.reads p = false ∧ view pl.binds p = none ∧ (∀ w, pl.allows ⟨p, w⟩ = false) ∧
        ∀ w, layerAllows pl.rules ⟨p, w⟩ = false) ∧
      ∀ q, file q = file p → i.reads q = false := by
  obtain ⟨⟨e, em, ep⟩, unholed⟩ := hiddenAt_witness hid
  refine ⟨Plan.unread_of ok em ep unholed, fun q same => ?_⟩
  rw [Bool.eq_false_iff]
  intro r
  obtain ⟨s, sm, sq⟩ := List.any_eq_true.mp r
  have sq := prefix_iff.mp sq
  have shownQ : hiddenAt i.hide i.holes q = false := by
    rw [Bool.eq_false_iff]
    intro hq
    obtain ⟨⟨e', em', eq'⟩, unholed'⟩ := hiddenAt_witness hq
    rw [(Plan.unread_of ok em' eq' unholed').1] at r
    cases r
  by_cases at_s : q = s
  · subst at_s
    have notHole : ¬ (q ∈ i.holes ∧ q.length + 1 = q.length) := fun ⟨_, l⟩ => by omega
    by_cases pe : p = e
    · subst pe
      exact apartByFile_apart clean q sm q (List.prefix_refl q) notHole p em same
    · exact h9 q sm q (List.prefix_refl q) notHole e em p ep (Ne.symm (Ne.symm pe)) same
  · rw [h7 s sm q sq at_s p same.symm hid] at shownQ
    cases shownQ

/-- A path the kind hides is unread under a plan that is made: no hole lies at it or above it (each
hole is one entry below a hidden path and no path the kind shows holds a hidden one), and the
mounts and the Landlock rules alone refuse it. -/
theorem Plan.hidden_unshown {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl)
    {h : HostPath} (hm : h ∈ i.hide) :
    i.reads h = false ∧ view pl.binds h = none ∧ (∀ w, pl.allows ⟨h, w⟩ = false) ∧
      ∀ w, layerAllows pl.rules ⟨h, w⟩ = false := by
  have placed := ConfineInput.placed (compile_ok ok).2.1
  obtain ⟨sharedNot', ownNot, tmpNot, entriesNot⟩ := placed.none_above_hidden hm (List.prefix_refl h)
  have sharedNot : ∀ s ∈ i.shared, ¬ s <+: h := fun s sm sh => by
    rcases mem_shared.mp sm with other | kind
    · exact apart_not_both (placed.other_hide other hm) sh (List.prefix_refl h)
    · exact (placed.kept s kind h hm).1 sh
  have reads : i.reads h = false := by
    rw [Bool.eq_false_iff]
    intro r
    obtain ⟨x, xm, xp⟩ := List.any_eq_true.mp r
    rcases List.mem_append.mp xm with s | o
    · exact sharedNot x s (prefix_iff.mp xp)
    · exact ownNot x o (prefix_iff.mp xp)
  obtain ⟨noView, _⟩ := Plan.unlisted_absent ok reads tmpNot entriesNot
  refine ⟨reads, noView, fun w => ?_, fun w => ?_⟩
  · rw [Bool.eq_false_iff]
    intro r
    have := Plan.allows_mount r
    simp [mountAllows, noView] at this
  · obtain ⟨_, _, rfl⟩ := compile_ok ok
    rw [Bool.eq_false_iff]
    intro r
    simp only [layerAllows, ConfineInput.plan, ConfineInput.rules, List.any_eq_true, Bool.and_eq_true,
      List.mem_append, List.mem_map, List.mem_cons, List.not_mem_nil, or_false] at r
    obtain ⟨r, mem, cov, right⟩ := r
    have cov := prefix_iff.mp cov
    rcases mem with ((((⟨s, sm, rfl⟩ | rfl) | ⟨a, _, rfl⟩) | rfl | rfl | rfl | rfl | rfl) | ⟨_, _, rfl⟩)
    · exact sharedNot s sm cov
    · exact ownNot _ (copy_own i) cov
    · exact ownNot _ (copy_own i) ((List.prefix_append _ _).trans cov)
    · exact ownNot _ (state_own i) cov
    · exact tmpNot cov
    · exact ownNot _ (socket_own i) cov
    · exact entriesNot _ (proc_entry i) cov
    · exact entriesNot _ (dev_entry i) cov
    · cases right

/-- A path the kind hides is never shown, whatever the values of the task call. The rule is over
the declaration's templates (`clearOfHide`, which building a `Confinement` checks): for any
values, each path of the host its `read` shows as it is lies in no hidden path, and the worker
takes as holes only the holes `fill_confinement` made of the declaration (`fillHoles`), each a
hidden path and the value of one field of a template that is that hidden path and that field. A
plan made of them leaves the hidden path unread: no mount shows it, a process may neither read
nor write it, and the Landlock rules alone refuse both. -/
theorem Plan.hide_never_shown {read : List Template} {hide : List HostPath}
    (rule : read.all (clearOfHide hide false) = true) {v : Field → String} {shown holes : List HostPath}
    (filled : fillHoles v hide read = some (shown, holes)) {f : List Mechanism} {i : ConfineInput} {pl : Plan}
    (hi : i.hide = hide) (ho : i.holes = holes) (ok : compile f i = .ok pl) {h : HostPath} (hm : h ∈ hide) :
    (i.reads h = false ∧ view pl.binds h = none ∧ (∀ w, pl.allows ⟨h, w⟩ = false) ∧
        ∀ w, layerAllows pl.rules ⟨h, w⟩ = false) ∧
      (∀ p ∈ shown, ∀ e ∈ hide, ¬ e <+: p) ∧
      ∀ o ∈ i.holes, ∃ e ∈ hide, ∃ t ∈ read, t.holeOf e = true ∧ ∃ fld, o = e ++ [v fld] :=
  ⟨Plan.hidden_unshown ok (hi ▸ hm), (fillHoles_clear rule filled).1, ho ▸ (fillHoles_clear rule filled).2⟩

/-- Under a hidden path a launch reads only in its holes: a path under a hidden one that the
confinement lets the launch read lies under a hole, and a hole is one entry below a hidden path. -/
theorem Plan.hide_shows_only_holes {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl)
    {e p : HostPath} (em : e ∈ i.hide) (ep : e <+: p) (r : i.reads p = true) :
    ∃ o ∈ i.holes, o <+: p ∧ ∃ h ∈ i.hide, h <+: o ∧ o.length = h.length + 1 := by
  have placed := ConfineInput.placed (compile_ok ok).2.1
  by_cases holed : ∃ o ∈ i.holes, o <+: p
  · obtain ⟨o, om, op⟩ := holed
    exact ⟨o, om, op, placed.holes o om⟩
  · have unholed : ∀ o ∈ i.holes, ¬ o <+: p := fun o om op => holed ⟨o, om, op⟩
    have := (Plan.unread_of ok em ep unholed).1
    rw [r] at this
    cases this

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

/-- A directory bubblewrap makes in a hidden place names only what leads to a hole: each name
leads to a path the kind shows that is not hidden. -/
theorem Plan.hide_listing {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl)
    {p : HostPath} (hid : hiddenAt i.hide i.holes p = true) {n : String} (mem : n ∈ listing pl.binds p) :
    ∃ k ∈ i.kindRead, (p ++ [n]) <+: k ∧ hiddenAt i.hide i.holes k = false := by
  have placed := ConfineInput.placed (compile_ok ok).2.1
  obtain ⟨⟨e, em, ep⟩, _⟩ := hiddenAt_witness hid
  obtain ⟨b, bm, nb⟩ := listing_leads mem
  have eb : e <+: b.path := ep.trans ((List.prefix_append _ _).trans nb)
  obtain ⟨_, _, rfl⟩ := compile_ok ok
  have fromOwn : ∀ x ∈ i.own, x <+: b.path → False := fun x xm xb =>
    apart_not_both (placed.hide_apart em (List.mem_append_left _ (List.mem_append_right _ xm))) eb xb
  have fromEntry : ∀ x ∈ i.entries, b.path = x → False := fun x xm bx =>
    apart_not_both (placed.hide_apart em (List.mem_append_right _ xm)) eb (by rw [bx]; exact List.prefix_refl _)
  rcases i.mem_binds bm with ⟨bp, _⟩ | ⟨bp, _⟩ | ⟨l, lm, bp, _⟩ | ⟨s, _⟩ | ⟨bp, _⟩ | ⟨w, _, bp, _⟩ | ⟨bp, _⟩ | ⟨bp, _⟩ |
    ⟨g, _, bp, _⟩ | ⟨m, _, bp, _⟩ | ⟨bp, _⟩
  · exact (fromEntry _ (proc_entry i) bp).elim
  · exact (fromEntry _ (dev_entry i) bp).elim
  · exact (fromEntry _ (link_entry lm) bp).elim
  · rcases mem_shared.mp s with other | kind
    · exact (apart_not_both (placed.other_hide other em) (List.prefix_refl _) eb).elim
    · exact ⟨b.path, kind, nb, (placed.kept _ kind e em).2 eb⟩
  · exact (fromOwn _ (copy_own i) (bp ▸ List.prefix_refl _)).elim
  · exact (fromOwn _ (copy_own i) (bp ▸ List.prefix_append _ _)).elim
  · exact (fromOwn _ (state_own i) (bp ▸ List.prefix_refl _)).elim
  · exact (apart_not_both (placed.hide_apart (x := i.tmp) em (by simp)) eb (by rw [bp]; exact List.prefix_refl _)).elim
  · exact (fromOwn _ (copy_own i) (bp ▸ List.prefix_append _ _)).elim
  · exact (fromOwn _ (copy_own i) (bp ▸ List.prefix_append _ _)).elim
  · exact (fromOwn _ (socket_own i) (bp ▸ List.prefix_refl _)).elim

/-- Names are kept apart by the mounts, not by Landlock: a rule that lets a process list a
directory lets it list beneath it, hidden directories among them, and read no file there. -/
theorem Plan.lists_beneath {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl)
    {d p : HostPath} (dm : d ∈ i.listable) (dp : d <+: p) :
    layerLists pl.rules p = true ∧ ∀ w, (⟨d, .list⟩ : Rule).right.allows w = false := by
  obtain ⟨_, _, rfl⟩ := compile_ok ok
  refine ⟨List.any_eq_true.mpr ⟨⟨d, .list⟩, ?_, prefix_iff.mpr dp⟩, fun w => rfl⟩
  simp [ConfineInput.plan, ConfineInput.rules, dm]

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
    refine ⟨rfl, (fun up => by rw [List.contains_iff_mem.mpr up] at noUp; cases noUp), ?_,
      fun o om oh => (all o (List.mem_filter.mpr ⟨om, prefix_iff.mpr oh⟩)).symm⟩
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

/-- info: 'Contraagent.Plan.hide_never_shown' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Plan.hide_never_shown

/-- info: 'Contraagent.apartByFile_apart' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms apartByFile_apart

/-- info: 'Contraagent.Plan.hide_unread' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Plan.hide_unread

/-- info: 'Contraagent.fill_resolved_within' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms fill_resolved_within

end Contraagent
