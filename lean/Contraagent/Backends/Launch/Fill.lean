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

/-- info: 'Contraagent.fillPath_within' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms fillPath_within

end Contraagent
