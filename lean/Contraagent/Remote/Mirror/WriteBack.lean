import Contraagent.Remote.Mirror

/-!
# A write-back writes only what it declares, and only over what has not changed

Of the description of `Mirror`, whatever the worker reports:

* `writeBack_declared`: a write-back changes a path of the directory only when the report
  names a path that stays in the directory, that the task's patterns declare, and that the
  file system takes for the same file.
* `writeBack_checked`: a write-back that writes found every path it writes as it was when the
  copy was made.
* `writeBack_unwritten`: a write-back that is refused or dropped changes nothing.
* `writeBack_intoGit`, `writeBack_never_git`: a write-back of a kind with a confinement whose
  kept changes go into a git directory (`.git` in any form a host reads as it, at any depth)
  is refused as a whole, those paths named, and one that changes the directory does so only
  through changes of paths in no git directory.
* `finish_dropped`: a failed attempt of a kind that does not keep a failed attempt's changes
  writes nothing.
* `finish_once`: an attempt's copy is written back once: a second `finish` of its name finds
  no copy and writes nothing.
-/

namespace Contraagent

/-- Whether a write-back wrote. -/
def WriteBack.wrote : WriteBack → Bool
  | .written _ _ => true
  | _ => false

theorem applyChanges_changed {sameFile : String → String → Bool} {changes : List Change} {dir : Dir} {q : String}
    (changed : applyChanges sameFile changes dir q ≠ dir q) : ∃ ch ∈ changes, sameFile q ch.path = true := by
  unfold applyChanges at changed
  cases found : changes.reverse.find? (fun ch => sameFile q ch.path) with
  | none => rw [found] at changed; exact absurd rfl changed
  | some ch =>
    refine ⟨ch, List.mem_reverse.mp (List.mem_of_find?_eq_some found), ?_⟩
    exact List.find?_some (p := fun ch : Change => sameFile q ch.path) found

theorem applyChanges_out {sameFile : String → String → Bool} {changes : List Change} (dir : Dir) {q : String}
    (apart : ∀ ch ∈ changes, sameFile q ch.path = false) : applyChanges sameFile changes dir q = dir q := by
  unfold applyChanges
  cases found : changes.reverse.find? (fun ch => sameFile q ch.path) with
  | none => rfl
  | some ch =>
    have := apart ch (List.mem_reverse.mp (List.mem_of_find?_eq_some found))
    have named : sameFile q ch.path = true := List.find?_some (p := fun ch : Change => sameFile q ch.path) found
    rw [named] at this
    exact absurd this (by decide)

/-- What the changes leave at a path one of them names does not depend on the directory. -/
theorem applyChanges_in {sameFile : String → String → Bool} {changes : List Change} (d1 d2 : Dir) {q : String}
    (named : ∃ ch ∈ changes, sameFile q ch.path = true) :
    applyChanges sameFile changes d1 q = applyChanges sameFile changes d2 q := by
  unfold applyChanges
  cases found : changes.reverse.find? (fun ch => sameFile q ch.path) with
  | some ch => rfl
  | none =>
    obtain ⟨ch, mem, same⟩ := named
    have := List.find?_eq_none.mp found ch (List.mem_reverse.mpr mem)
    exact absurd same this

theorem mem_keptChanges {declared : String → Bool} {changes : List Change} {ch : Change} :
    ch ∈ keptChanges declared changes ↔ ch ∈ changes ∧ safePath ch.path = true ∧ declared ch.path = true := by
  simp [keptChanges, Bool.and_eq_true]

/-- The directory a write-back leaves: the changes kept written to it when it wrote, else as it is. -/
theorem writeBack_snd (sameFile : String → String → Bool) (declared : String → Bool) (before dir : Dir)
    (write confined : Bool) (changes : List Change) :
    (writeBack sameFile declared before dir write confined changes).2 =
      if (writeBack sameFile declared before dir write confined changes).1.wrote then
        applyChanges sameFile (keptChanges declared changes) dir
      else dir := by
  unfold writeBack
  split
  · rfl
  · split
    · rfl
    · split <;> rfl

/-- A write-back changes a path only through a change the report names of a path that stays in
the directory, that the task's patterns declare, and that the file system takes for the
same file. -/
theorem writeBack_declared {sameFile : String → String → Bool} {declared : String → Bool} {before dir : Dir}
    {write confined : Bool} {changes : List Change} {q : String}
    (changed : (writeBack sameFile declared before dir write confined changes).2 q ≠ dir q) :
    ∃ ch ∈ changes, safePath ch.path = true ∧ declared ch.path = true ∧ sameFile q ch.path = true := by
  rw [writeBack_snd] at changed
  split at changed
  · obtain ⟨ch, mem, same⟩ := applyChanges_changed changed
    obtain ⟨inChanges, safe, decl⟩ := mem_keptChanges.mp mem
    exact ⟨ch, inChanges, safe, decl, same⟩
  · exact absurd rfl changed

/-- A write-back that wrote found each path it wrote holding what it held when the copy was made. -/
theorem writeBack_checked {sameFile : String → String → Bool} {declared : String → Bool} {before dir : Dir}
    {write confined : Bool} {changes : List Change}
    (wrote : (writeBack sameFile declared before dir write confined changes).1.wrote = true) :
    ∀ ch ∈ keptChanges declared changes, dir ch.path = before ch.path := by
  intro ch mem
  unfold writeBack at wrote
  split at wrote
  · simp [WriteBack.wrote] at wrote
  split at wrote
  · simp [WriteBack.wrote] at wrote
  · cases found : (keptChanges declared changes).find? (fun ch => dir ch.path != before ch.path) with
    | some x => rw [found] at wrote; simp [WriteBack.wrote] at wrote
    | none =>
      have := List.find?_eq_none.mp found ch mem
      simpa using this

/-- A write-back that did not write changes nothing. -/
theorem writeBack_unwritten {sameFile : String → String → Bool} {declared : String → Bool} {before dir : Dir}
    {write confined : Bool} {changes : List Change}
    (none_ : (writeBack sameFile declared before dir write confined changes).1.wrote = false) :
    (writeBack sameFile declared before dir write confined changes).2 = dir := by
  rw [writeBack_snd, none_]
  rfl

/-- A write-back of a kind with a confinement, to be written, whose kept changes go into a git
directory is refused as a whole, with those paths, and changes nothing. -/
theorem writeBack_intoGit {sameFile : String → String → Bool} {declared : String → Bool} {before dir : Dir}
    {changes : List Change} (git : gitPaths declared changes ≠ []) :
    writeBack sameFile declared before dir true true changes = (.intoGit (gitPaths declared changes), dir) := by
  unfold writeBack
  have : (gitPaths declared changes).isEmpty = false := by
    cases h : gitPaths declared changes with
    | nil => exact absurd h git
    | cons _ _ => rfl
  simp [this]

/-- A write-back of a kind with a confinement changes a path of the directory only through a
change the report names of a path in no git directory, that stays in the directory, that the
task's patterns declare, and that the file system takes for the same file. -/
theorem writeBack_never_git {sameFile : String → String → Bool} {declared : String → Bool} {before dir : Dir}
    {write : Bool} {changes : List Change} {q : String}
    (changed : (writeBack sameFile declared before dir write true changes).2 q ≠ dir q) :
    ∃ ch ∈ changes, gitPath ch.path = false ∧ safePath ch.path = true ∧ declared ch.path = true ∧
      sameFile q ch.path = true := by
  obtain ⟨ch, mem, safe, decl, same⟩ := writeBack_declared changed
  refine ⟨ch, mem, ?_, safe, decl, same⟩
  cases w : write
  · rw [w] at changed
    simp [writeBack] at changed
  cases g : gitPath ch.path
  · rfl
  · have kept : ch ∈ keptChanges declared changes := mem_keptChanges.mpr ⟨mem, safe, decl⟩
    have inGit : ch.path ∈ gitPaths declared changes := by
      simp only [gitPaths, List.mem_map, List.mem_filter]
      exact ⟨ch, ⟨kept, g⟩, rfl⟩
    have ne : gitPaths declared changes ≠ [] := fun e => by rw [e] at inGit; cases inGit
    rw [w, writeBack_intoGit ne] at changed
    exact absurd rfl changed

namespace MirrorState

/-- A failed attempt of a kind that does not keep a failed attempt's changes writes nothing. -/
theorem finish_dropped (sameFile : String → String → Bool) (declared : String → Bool) (dir : Dir)
    (workspace : String) (confined : Bool) (changes : List Change) (s : MirrorState) :
    (s.finish sameFile declared dir workspace false false confined changes).2.1 = dir := by
  unfold finish
  cases s.copies.find? (·.workspace == workspace) with
  | none => rfl
  | some copy => simp [writeBack]

/-- What `finish` writes, it writes as a write-back of the copy of its name. -/
theorem finish_writeBack (sameFile : String → String → Bool) (declared : String → Bool) (dir : Dir)
    (workspace : String) (ok keepsFailed confined : Bool) (changes : List Change) (s : MirrorState) :
    ((s.finish sameFile declared dir workspace ok keepsFailed confined changes).2.1 = dir ∧
      (s.finish sameFile declared dir workspace ok keepsFailed confined changes).1 = .unknown) ∨
    ∃ copy ∈ s.copies, copy.workspace = workspace ∧
      (s.finish sameFile declared dir workspace ok keepsFailed confined changes).1 =
        (writeBack sameFile declared copy.before dir (ok || keepsFailed) confined changes).1 ∧
      (s.finish sameFile declared dir workspace ok keepsFailed confined changes).2.1 =
        (writeBack sameFile declared copy.before dir (ok || keepsFailed) confined changes).2 := by
  unfold finish
  cases found : s.copies.find? (·.workspace == workspace) with
  | none => exact .inl ⟨rfl, rfl⟩
  | some copy =>
    refine .inr ⟨copy, List.mem_of_find?_eq_some found, ?_, rfl, rfl⟩
    simpa using List.find?_some found

/-- An attempt's copy is written back once: a second `finish` of its name, with no `begin`
between, finds no copy and writes nothing. -/
theorem finish_once (sameFile : String → String → Bool) (declared declared' : String → Bool) (dir dir' : Dir)
    (workspace : String) (ok ok' keepsFailed keepsFailed' confined confined' : Bool) (changes changes' : List Change) (s : MirrorState) :
    let s' := (s.finish sameFile declared dir workspace ok keepsFailed confined changes).2.2
    (s'.finish sameFile declared' dir' workspace ok' keepsFailed' confined' changes').1 = .unknown ∧
      (s'.finish sameFile declared' dir' workspace ok' keepsFailed' confined' changes').2.1 = dir' := by
  intro s'
  have gone : s'.copies.find? (·.workspace == workspace) = none := by
    have copies : s'.copies = s.copies ∨ s'.copies = s.copies.filter (·.workspace != workspace) := by
      unfold s' finish
      cases s.copies.find? (·.workspace == workspace) with
      | none => exact .inl rfl
      | some _ => exact .inr rfl
    rcases copies with same | filtered
    · have : s'.copies.find? (·.workspace == workspace) = s.copies.find? (·.workspace == workspace) := by rw [same]
      rw [this]
      unfold s' finish at same
      cases found : s.copies.find? (·.workspace == workspace) with
      | none => rfl
      | some copy =>
        rw [found] at same
        have mem := List.mem_of_find?_eq_some found
        have named := List.find?_some found
        simp only at same
        rw [← same] at mem
        simp only [List.mem_filter] at mem
        simp at named
        simp [named] at mem
    · rw [filtered, List.find?_eq_none]
      intro x mem
      simp only [List.mem_filter, bne_iff_ne, ne_eq] at mem
      simpa using mem.2
  unfold finish
  rw [gone]
  exact ⟨rfl, rfl⟩

end MirrorState

/-- info: 'Contraagent.writeBack_declared' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms writeBack_declared

end Contraagent
