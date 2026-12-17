import Contraagent.Backends.Launch

/-!
# A value of the task call stays in its place

Of `fillPath`, the paths of a confinement with the task call's values filled in:

* `fillPath_parent`: the filled path begins with its template's declared parent, whatever the
  values, and has one segment for each of the template's.
* `fillPath_named`: each segment that names a field fills in to one name: not empty, not `.` or
  `..`, and with no `/`. So a value can neither climb out of the declared parent nor reach past
  its own segment.
* `fillPath_within`: a placeholder's value never names a path outside its declared parent: the
  filled path is the parent, then names alone, when the template's own segments are names.
* `fill_clear`, `fillHoles_clear`: a value of the task call never decides whether a hidden path is
  shown. Of a confinement whose paths keep clear of what it hides (`clearOfHide`, which building
  a `Confinement` checks), every path a task call fills in lies in no hidden path, whatever the
  values, but a hole; and each hole is a hidden path and the value of one field, one entry below
  it, made from a template of the declaration that is that hidden path and one field.
-/

namespace Contraagent

/-- What a value that is `fillable` gives: characters, not all dots, none of them `/`. -/
theorem fillable_spec {s : String} (h : fillable s = true) :
    s.toList ≠ [] ∧ (∃ c ∈ s.toList, c ≠ '.') ∧ ∀ c ∈ s.toList, c ≠ '/' := by
  simp only [fillable, Bool.and_eq_true, Bool.not_eq_true', List.isEmpty_eq_false_iff, List.all_eq_false,
    List.all_eq_true, bne_iff_ne, ne_eq, beq_iff_eq] at h
  obtain ⟨⟨ne, ⟨c, cm, cd⟩⟩, each⟩ := h
  exact ⟨ne, ⟨c, cm, cd⟩, fun c cm => (each c cm).1.1⟩

theorem fillSegment_toList (v : Field → String) (seg : List Piece) :
    (fillSegment v seg).toList = seg.flatMap fun p => (p.fill v).toList := by
  simp [fillSegment, List.flatMap_map]

theorem fillPath_some {v : Field → String} {t : Template} {p : List String} (h : fillPath v t = some p) :
    p = t.map (fillSegment v) ∧ ∀ f ∈ t.fields, fillable (v f) = true := by
  unfold fillPath at h
  split at h
  · rename_i all
    cases h
    exact ⟨rfl, fun f mem => List.all_eq_true.mp all f mem⟩
  · cases h

/-- A literal segment fills in to the same text whatever the values. -/
theorem fillSegment_literal {seg : List Piece} (lit : seg.all Piece.literal = true) (v w : Field → String) :
    fillSegment v seg = fillSegment w seg := by
  unfold fillSegment
  congr 1
  apply List.map_congr_left
  intro p mem
  have := List.all_eq_true.mp lit p mem
  cases p with
  | lit _ => rfl
  | field _ => cases this

/-- The filled path begins with its template's declared parent, whatever the values, and has one
segment for each of the template's. -/
theorem fillPath_parent {v : Field → String} {t : Template} {p : List String} (h : fillPath v t = some p) :
    t.parent <+: p ∧ p.length = t.length := by
  obtain ⟨rfl, _⟩ := fillPath_some h
  refine ⟨?_, by simp⟩
  have split : t.map (fillSegment v) =
      (t.takeWhile (·.all Piece.literal)).map (fillSegment v) ++ (t.dropWhile (·.all Piece.literal)).map (fillSegment v) := by
    rw [← List.map_append, List.takeWhile_append_dropWhile]
  rw [split]
  have same : (t.takeWhile (·.all Piece.literal)).map (fillSegment v) = t.parent := by
    unfold Template.parent
    apply List.map_congr_left
    intro seg mem
    exact fillSegment_literal (List.all_eq_true.mp List.all_takeWhile seg mem) v _
  rw [same]
  exact List.prefix_append _ _

/-- The characters of a field's value are among those of the segment it fills. -/
theorem value_in_segment {v : Field → String} {seg : List Piece} {f : Field} (mem : Piece.field f ∈ seg)
    {c : Char} (cm : c ∈ (v f).toList) : c ∈ (fillSegment v seg).toList := by
  rw [fillSegment_toList]
  exact List.mem_flatMap.mpr ⟨.field f, mem, cm⟩

theorem field_of_named {seg : List Piece} (named : seg.all Piece.literal = false) : ∃ f, Piece.field f ∈ seg := by
  obtain ⟨p, mem, nl⟩ := List.all_eq_false.mp named
  cases p with
  | lit _ => simp [Piece.literal] at nl
  | field f => exact ⟨f, mem⟩

theorem field_mem_fields {t : Template} {seg : List Piece} (sm : seg ∈ t) {f : Field} (fm : Piece.field f ∈ seg) :
    f ∈ t.fields :=
  List.mem_flatMap.mpr ⟨seg, sm, List.mem_filterMap.mpr ⟨.field f, fm, rfl⟩⟩

/-- Each segment that names a field fills in to one name: not empty, not `.` or `..`, and, when
the template's text holds no `/` in a segment, with no `/`. -/
theorem fillPath_named {v : Field → String} {t : Template} {p : List String} (h : fillPath v t = some p)
    (slashless : ∀ seg ∈ t, ∀ text, Piece.lit text ∈ seg → '/' ∉ text.toList) {seg : List Piece} (sm : seg ∈ t)
    (named : seg.all Piece.literal = false) :
    fillSegment v seg ≠ "" ∧ fillSegment v seg ≠ "." ∧ fillSegment v seg ≠ ".." ∧
      '/' ∉ (fillSegment v seg).toList := by
  obtain ⟨_, fit⟩ := fillPath_some h
  obtain ⟨f, fm⟩ := field_of_named named
  obtain ⟨ne, ⟨c, cm, cd⟩, noSlash⟩ := fillable_spec (fit f (field_mem_fields sm fm))
  have inSeg : c ∈ (fillSegment v seg).toList := value_in_segment fm cm
  have notDots : ∀ s : String, (s = "" ∨ s = "." ∨ s = "..") → c ∉ s.toList := by
    rintro s (rfl | rfl | rfl) <;> simp [cd]
  refine ⟨fun e => notDots _ (.inl e) (e ▸ inSeg), fun e => notDots _ (.inr (.inl e)) (e ▸ inSeg),
    fun e => notDots _ (.inr (.inr e)) (e ▸ inSeg), fun slash => ?_⟩
  rw [fillSegment_toList] at slash
  obtain ⟨q, qm, qs⟩ := List.mem_flatMap.mp slash
  cases q with
  | lit text => exact slashless seg sm text qm qs
  | field g =>
    obtain ⟨_, _, gs⟩ := fillable_spec (fit g (field_mem_fields sm qm))
    exact gs '/' qs rfl

/-- A placeholder's value never names a path outside its declared parent: when the template's own
segments are names (none empty, `.` or `..`, none with `/`), the filled path is the declared
parent followed by names alone, as many as the template has segments below the parent. -/
theorem fillPath_within {v : Field → String} {t : Template} {p : List String} (h : fillPath v t = some p)
    (slashless : ∀ seg ∈ t, ∀ text, Piece.lit text ∈ seg → '/' ∉ text.toList)
    (names : ∀ seg ∈ t, seg.all Piece.literal = true →
      fillSegment v seg ≠ "" ∧ fillSegment v seg ≠ "." ∧ fillSegment v seg ≠ "..") :
    ∃ rest, p = t.parent ++ rest ∧ rest.length = t.length - t.parent.length ∧
      ∀ s ∈ rest, s ≠ "" ∧ s ≠ "." ∧ s ≠ ".." ∧ '/' ∉ s.toList := by
  obtain ⟨pre, len⟩ := fillPath_parent h
  obtain ⟨rest, e⟩ := pre
  obtain ⟨rfl, _⟩ := fillPath_some h
  refine ⟨rest, e.symm, ?_, fun s sm => ?_⟩
  · have := congrArg List.length e
    simp only [List.length_append, List.length_map] at this
    omega
  · have whole : s ∈ t.map (fillSegment v) := e ▸ List.mem_append_right _ sm
    obtain ⟨seg, segm, rfl⟩ := List.mem_map.mp whole
    cases lit : seg.all Piece.literal with
    | false => exact fillPath_named h slashless segm lit
    | true =>
      obtain ⟨a, b, c⟩ := names seg segm lit
      refine ⟨a, b, c, fun slash => ?_⟩
      rw [fillSegment_toList] at slash
      obtain ⟨q, qm, qs⟩ := List.mem_flatMap.mp slash
      cases q with
      | lit text => exact slashless seg segm text qm qs
      | field g => cases List.all_eq_true.mp lit _ qm

theorem takeWhile_all {α : Type} {p : α → Bool} : ∀ {l : List α}, l.all p = true → l.takeWhile p = l
  | [], _ => rfl
  | a :: l, h => by
    simp only [List.all_cons, Bool.and_eq_true] at h
    rw [List.takeWhile_cons_of_pos h.1, takeWhile_all h.2]

/-- A template that names no field fills in to its declared parent, whatever the values. -/
theorem fillPath_whole {v : Field → String} {t : Template} {p : List String} (h : fillPath v t = some p)
    (whole : t.whole = true) : p = t.parent := by
  obtain ⟨⟨rest, e⟩, len⟩ := fillPath_parent h
  have all : t.takeWhile (·.all Piece.literal) = t := takeWhile_all whole
  have plen : t.parent.length = t.length := by simp [Template.parent, all]
  have : rest.length = 0 := by
    have := congrArg List.length e
    simp only [List.length_append] at this
    omega
  rw [← e, List.length_eq_zero_iff.mp this, List.append_nil]

/-- A hole of a hidden path `e` fills in to `e` and the value of its field. -/
theorem fillPath_hole {v : Field → String} {t : Template} {p : List String} (h : fillPath v t = some p)
    {e : List String} (hole : t.holeOf e = true) : ∃ f, p = e ++ [v f] := by
  simp only [Template.holeOf, Bool.and_eq_true, beq_iff_eq] at hole
  obtain ⟨⟨par, len⟩, last⟩ := hole
  obtain ⟨⟨rest, pe⟩, plen⟩ := fillPath_parent h
  obtain ⟨rfl, _⟩ := fillPath_some h
  rw [par] at pe
  have one : rest.length = 1 := by
    have := congrArg List.length pe
    simp only [List.length_append, List.length_map] at this
    omega
  obtain ⟨y, rfl⟩ := List.length_eq_one_iff.mp one
  cases tl : t.getLast? with
  | none => simp [tl] at last
  | some seg =>
    rw [tl] at last
    match seg, last with
    | [.field f], _ =>
      refine ⟨f, ?_⟩
      have := congrArg List.getLast? pe
      rw [List.getLast?_map, tl, List.getLast?_append] at this
      simp only [Option.map_some, List.getLast?_singleton, Option.some_or] at this
      rw [← pe]
      simp only [fillSegment, List.map_cons, List.map_nil, Piece.fill, String.join_cons, String.join_nil,
        String.append_empty, Option.some.injEq] at this
      rw [this]

/-- A value of the task call never decides whether a hidden path is shown: a path of the host a
confinement shows that keeps clear of what it hides (`clearOfHide`), filled in for any values,
lies in no hidden path (and, a mount's or one with a field, holds none), or it is a hole of that
hidden path that holds no other hidden path: the hidden path and the value of one field. -/
theorem fill_clear {hide : List (List String)} {mount : Bool} {t : Template} (clear : clearOfHide hide mount t = true)
    {v : Field → String} {p : List String} (filled : fillPath v t = some p) {h : List String} (hm : h ∈ hide) :
    (¬ h <+: p ∧ (mount = true ∨ t.whole = false → ¬ p <+: h)) ∨
      (mount = false ∧ t.holeOf h = true ∧ (∃ f, p = h ++ [v f]) ∧ ∀ o ∈ hide, o ≠ h → ¬ h <+: o) := by
  have each := List.all_eq_true.mp clear h hm
  obtain ⟨⟨rest, pe⟩, _⟩ := fillPath_parent filled
  have parP : t.parent <+: p := ⟨rest, pe⟩
  split at each
  · rename_i whole
    have eq := fillPath_whole filled whole
    simp only [Bool.and_eq_true, Bool.not_eq_true', Bool.or_eq_true] at each
    obtain ⟨notIn, notHolds⟩ := each
    refine .inl ⟨fun hp => ?_, fun m ph => ?_⟩
    · rw [← eq] at notIn
      rw [List.isPrefixOf_iff_prefix.mpr hp] at notIn
      cases notIn
    · rcases m with m | w
      · rcases notHolds with nm | nh
        · rw [m] at nm; cases nm
        · rw [← eq, List.isPrefixOf_iff_prefix.mpr ph] at nh; cases nh
      · rw [w] at whole; cases whole
  · rename_i named
    simp only [Bool.or_eq_true, Bool.and_eq_true, Bool.not_eq_true', List.all_eq_true, beq_iff_eq] at each
    rcases each with ⟨notIn, notHolds⟩ | ⟨⟨nm, hole⟩, alone⟩
    · refine .inl ⟨fun hp => ?_, fun _ ph => ?_⟩
      · rcases List.prefix_or_prefix_of_prefix hp parP with hq | qh
        · rw [List.isPrefixOf_iff_prefix.mpr hq] at notIn; cases notIn
        · rw [List.isPrefixOf_iff_prefix.mpr qh] at notHolds; cases notHolds
      · rw [List.isPrefixOf_iff_prefix.mpr (parP.trans ph)] at notHolds; cases notHolds
    · refine .inr ⟨by simpa using nm, hole, fillPath_hole filled hole, fun o om ne ho => ?_⟩
      rcases alone o om with same | nho
      · exact ne same
      · rw [List.isPrefixOf_iff_prefix.mpr ho] at nho; cases nho

/-- What `fill_confinement` makes of the paths of the host a confinement's `read` shows, when each
keeps clear of what it hides (as building a `Confinement` checks): whatever the task call's
values, each path it shows as it is lies in no hidden path, and each hole it keeps apart, which the
run hands the worker on the launch frame, is
a hidden path and the value of one field, made from a template of the declaration that is that
hidden path and one field. -/
theorem fillHoles_clear {v : Field → String} {hide : List (List String)} {read : List Template}
    (rule : read.all (clearOfHide hide false) = true) {shown holes : List (List String)}
    (filled : fillHoles v hide read = some (shown, holes)) :
    (∀ p ∈ shown, ∀ h ∈ hide, ¬ h <+: p) ∧
      ∀ o ∈ holes, ∃ h ∈ hide, ∃ t ∈ read, t.holeOf h = true ∧ ∃ f, o = h ++ [v f] := by
  induction read generalizing shown holes with
  | nil =>
    simp only [fillHoles, Option.some.injEq, Prod.mk.injEq] at filled
    obtain ⟨rfl, rfl⟩ := filled
    simp
  | cons t rest ih =>
    simp only [List.all_cons, Bool.and_eq_true] at rule
    unfold fillHoles at filled
    split at filled
    · rename_i p s' h' fp fr
      have ⟨ihs, ihh⟩ := ih rule.2 fr
      split at filled
      · rename_i isHole
        simp only [Option.some.injEq, Prod.mk.injEq] at filled
        obtain ⟨rfl, rfl⟩ := filled
        refine ⟨ihs, fun o om => ?_⟩
        rcases List.mem_cons.mp om with rfl | om
        · obtain ⟨e, em, he⟩ := List.any_eq_true.mp isHole
          exact ⟨e, em, t, List.mem_cons_self, he, fillPath_hole fp he⟩
        · obtain ⟨e, em, u, um, hu, rest⟩ := ihh o om
          exact ⟨e, em, u, List.mem_cons_of_mem _ um, hu, rest⟩
      · rename_i notHole
        simp only [Option.some.injEq, Prod.mk.injEq] at filled
        obtain ⟨rfl, rfl⟩ := filled
        refine ⟨fun q qm h hm => ?_, fun o om => ?_⟩
        · rcases List.mem_cons.mp qm with rfl | qm
          · rcases fill_clear rule.1 fp hm with ⟨notIn, _⟩ | ⟨_, hole, _⟩
            · exact notIn
            · exact absurd (List.any_eq_true.mpr ⟨h, hm, hole⟩) notHole
          · exact ihs q qm h hm
        · obtain ⟨e, em, u, um, hu, rest⟩ := ihh o om
          exact ⟨e, em, u, List.mem_cons_of_mem _ um, hu, rest⟩
    · cases filled

/-- info: 'Contraagent.fillHoles_clear' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms fillHoles_clear

/-- info: 'Contraagent.fillPath_within' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms fillPath_within

end Contraagent
