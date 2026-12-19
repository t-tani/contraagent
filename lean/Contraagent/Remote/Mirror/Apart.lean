import Contraagent.Remote.Mirror.WriteBack
import Contraagent.Execution.Changes.Sound

/-!
# The write-backs of two tasks that may run at once do not meet

Two tasks whose `changes` patterns the test of two tasks' patterns finds apart
(`mayOverlap` answers `none`) may run at once (`ReachableApart.apart` of the queue). Each
attempt works in a copy of the working directory made as it starts, and each is written back
as it ends, in either order. `writeBacks_commute`: in either order, each write-back ends as it
would alone on the directory both copies were made of, and the directory they leave is the
same. So neither refuses because of the other, and neither undoes what the other wrote.

The theorem assumes of the surroundings what the test of the patterns assumes: a path that a
task's `declared` answers for is covered by one of its covering patterns, as the test reads
them (`DeclaresBy`; `tests/test_conflicts.py` holds the code's reading to it); and the file
system takes two names for one file only when they are the same folded, and as an
equivalence (`FoldsNames`).
-/

namespace Contraagent

/-- What the theorem assumes of the file system: taking two names for one file is an
equivalence, and two names it takes for one file are the same folded, segment by segment. -/
structure FoldsNames (sameFile : String → String → Bool) : Prop where
  symm : ∀ p q, sameFile p q = true → sameFile q p = true
  trans : ∀ p q r, sameFile p q = true → sameFile q r = true → sameFile p r = true
  folds : ∀ p q, sameFile p q = true → (segmentsOf p).map (·.map fold) = (segmentsOf q).map (·.map fold)

/-- What the theorem assumes of a task's `declared`: a path it declares is covered by one of
the task's covering patterns, as the test of two tasks' patterns reads them. -/
def DeclaresBy (patterns : List String) (declared : String → Bool) : Prop :=
  ∀ path, declared path = true → ∃ pat ∈ covering patterns, RawCovers (rawParts pat) (segmentsOf path)

/-- The kept changes of two tasks whose patterns are apart name no file in common. -/
theorem kept_apart {sameFile : String → String → Bool} (fs : FoldsNames sameFile) {pa pb : List String}
    (apart : mayOverlap pa pb = none) {declaredA declaredB : String → Bool} (byA : DeclaresBy pa declaredA)
    (byB : DeclaresBy pb declaredB) {changesA changesB : List Change} :
    ∀ a ∈ keptChanges declaredA changesA, ∀ b ∈ keptChanges declaredB changesB, sameFile a.path b.path = false := by
  intro a am b bm
  cases same : sameFile a.path b.path
  · rfl
  · exfalso
    obtain ⟨_, _, da⟩ := mem_keptChanges.mp am
    obtain ⟨_, _, db⟩ := mem_keptChanges.mp bm
    obtain ⟨patA, inA, coversA⟩ := byA a.path da
    obtain ⟨patB, inB, coversB⟩ := byB b.path db
    exact mayOverlap_sound apart inA inB coversA coversB (fs.folds _ _ same)

theorem find?_congr {α : Type} {l : List α} {p q : α → Bool} (same : ∀ x ∈ l, p x = q x) : l.find? p = l.find? q := by
  induction l with
  | nil => rfl
  | cons x rest ih =>
    simp only [List.find?_cons]
    rw [same x (List.mem_cons_self ..)]
    rw [ih (fun y m => same y (List.mem_cons_of_mem _ m))]

/-- How a write-back ends depends on the directory only through the paths it would write. -/
theorem writeBack_fst_congr (sameFile : String → String → Bool) (declared : String → Bool) (before : Dir)
    {d1 d2 : Dir} (write confined : Bool) (changes : List Change)
    (agree : ∀ ch ∈ keptChanges declared changes, d1 ch.path = d2 ch.path) :
    (writeBack sameFile declared before d1 write confined changes).1 = (writeBack sameFile declared before d2 write confined changes).1 := by
  unfold writeBack
  split
  · rfl
  split
  · rfl
  · have : (keptChanges declared changes).find? (fun ch => d1 ch.path != before ch.path) =
        (keptChanges declared changes).find? (fun ch => d2 ch.path != before ch.path) :=
      find?_congr fun ch m => by rw [agree ch m]
    rw [this]
    split <;> rfl

/-- A write-back leaves a path that none of its kept changes names as it is. -/
theorem writeBack_out (sameFile : String → String → Bool) (declared : String → Bool) (before dir : Dir)
    (write confined : Bool) (changes : List Change) {q : String}
    (out : ∀ ch ∈ keptChanges declared changes, sameFile q ch.path = false) :
    (writeBack sameFile declared before dir write confined changes).2 q = dir q := by
  rw [writeBack_snd]
  split
  · exact applyChanges_out dir out
  · rfl

/-- In either order, the write-backs of two tasks whose patterns are apart each end as alone
on the directory both copies were made of, and leave the same directory. -/
theorem writeBacks_commute {sameFile : String → String → Bool} (fs : FoldsNames sameFile) {pa pb : List String}
    (apart : mayOverlap pa pb = none) {declaredA declaredB : String → Bool} (byA : DeclaresBy pa declaredA)
    (byB : DeclaresBy pb declaredB) (beforeA beforeB dir : Dir) (writeA writeB confinedA confinedB : Bool)
    (changesA changesB : List Change) :
    let wA := fun d => writeBack sameFile declaredA beforeA d writeA confinedA changesA
    let wB := fun d => writeBack sameFile declaredB beforeB d writeB confinedB changesB
    (wB (wA dir).2).1 = (wB dir).1 ∧ (wA (wB dir).2).1 = (wA dir).1 ∧
      ∀ q, (wB (wA dir).2).2 q = (wA (wB dir).2).2 q := by
  intro wA wB
  have disjoint := kept_apart fs apart byA byB (changesA := changesA) (changesB := changesB)
  -- What one leaves at a path the other's kept changes name is what was there.
  have aKeepsB : ∀ b ∈ keptChanges declaredB changesB, (wA dir).2 b.path = dir b.path := by
    intro b bm
    apply writeBack_out
    intro a am
    cases s : sameFile b.path a.path
    · rfl
    · have := fs.symm _ _ s
      rw [disjoint a am b bm] at this
      exact absurd this (by decide)
  have bKeepsA : ∀ a ∈ keptChanges declaredA changesA, (wB dir).2 a.path = dir a.path := by
    intro a am
    apply writeBack_out
    intro b bm
    have := disjoint a am b bm
    exact this
  have vB : (wB (wA dir).2).1 = (wB dir).1 :=
    writeBack_fst_congr _ _ _ _ _ _ fun b bm => aKeepsB b bm
  have vA : (wA (wB dir).2).1 = (wA dir).1 :=
    writeBack_fst_congr _ _ _ _ _ _ fun a am => bKeepsA a am
  refine ⟨vB, vA, fun q => ?_⟩
  by_cases touchB : ∃ b ∈ keptChanges declaredB changesB, sameFile q b.path = true
  · -- `q` is the other's: no kept change of `A` names it.
    have outA : ∀ a ∈ keptChanges declaredA changesA, sameFile q a.path = false := by
      intro a am
      obtain ⟨b, bm, qb⟩ := touchB
      cases qa : sameFile q a.path
      · rfl
      · have ab := fs.trans _ _ _ (fs.symm _ _ qa) qb
        rw [disjoint a am b bm] at ab
        exact absurd ab (by decide)
    have aLeaves : (wA dir).2 q = dir q := writeBack_out _ _ _ _ _ _ _ outA
    show (wB (wA dir).2).2 q = (wA (wB dir).2).2 q
    rw [writeBack_out _ _ _ _ _ _ _ outA]
    show (writeBack sameFile declaredB beforeB (wA dir).2 writeB confinedB changesB).2 q =
      (writeBack sameFile declaredB beforeB dir writeB confinedB changesB).2 q
    rw [writeBack_snd, writeBack_snd sameFile declaredB beforeB dir]
    have v : (writeBack sameFile declaredB beforeB (wA dir).2 writeB confinedB changesB).1 =
        (writeBack sameFile declaredB beforeB dir writeB confinedB changesB).1 := vB
    rw [v]
    split
    · exact applyChanges_in _ _ touchB
    · exact aLeaves
  · have outB : ∀ b ∈ keptChanges declaredB changesB, sameFile q b.path = false := by
      intro b bm
      cases qb : sameFile q b.path
      · rfl
      · exact absurd ⟨b, bm, qb⟩ touchB
    have bLeaves : (wB dir).2 q = dir q := writeBack_out _ _ _ _ _ _ _ outB
    show (wB (wA dir).2).2 q = (wA (wB dir).2).2 q
    rw [writeBack_out _ _ _ _ _ _ _ outB]
    show (writeBack sameFile declaredA beforeA dir writeA confinedA changesA).2 q =
      (writeBack sameFile declaredA beforeA (wB dir).2 writeA confinedA changesA).2 q
    rw [writeBack_snd, writeBack_snd sameFile declaredA beforeA (wB dir).2]
    have v : (writeBack sameFile declaredA beforeA (wB dir).2 writeA confinedA changesA).1 =
        (writeBack sameFile declaredA beforeA dir writeA confinedA changesA).1 := vA
    rw [v]
    split
    · by_cases touchA : ∃ a ∈ keptChanges declaredA changesA, sameFile q a.path = true
      · exact applyChanges_in _ _ touchA
      · have outA : ∀ a ∈ keptChanges declaredA changesA, sameFile q a.path = false := by
          intro a am
          cases qa : sameFile q a.path
          · rfl
          · exact absurd ⟨a, am, qa⟩ touchA
        rw [applyChanges_out _ outA, applyChanges_out _ outA, bLeaves]
    · exact bLeaves.symm

/-- info: 'Contraagent.writeBacks_commute' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms writeBacks_commute

end Contraagent
