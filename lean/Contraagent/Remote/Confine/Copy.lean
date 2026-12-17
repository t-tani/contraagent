import Contraagent.Remote.Confine.Plan

/-!
# A hidden file does not leave the run's host

C10, of what the run sends a worker for a confined launch (`sends`, `copyOf`) and of the copy
that `Mirror` keeps of it:

* `copy_within`: the run sends a file of the working directory only when it is in no git
  directory, and a `read` pattern matches it or it is under a `write` directory and the worker's
  `exclude` leaves it in, or the launch needs it; and it sends it as it is.
* `copy_no_git`: the run sends no file in a git directory, in any form some host reads as `.git`,
  whatever the patterns, the values filled in for the task call and the files the launch needs.
* `copy_hidden`, `begin_hidden`: a file it does not send is in no copy, and the copy `Mirror`
  makes for the launch holds no file at its path.
* `Plan.hidden_unmounted`: no plan shows the run's working directory itself, when it is on the
  worker's host and among what the plan hides: the launch sees its files through the copy alone.

These hold whatever the worker does: the run decides what it sends.
-/

namespace Contraagent

/-- C10: the run sends a file of the working directory only when it is in no git directory, and
a `read` pattern matches it or it is under a `write` directory and `exclude` leaves it in, or the
launch needs it; and it sends it as it is. -/
theorem copy_within {readMatches excluded : String → Bool} {c : Confinement} {needed : List String} {dir : Dir}
    {path digest : String} (h : copyOf readMatches excluded c needed dir path = some digest) :
    dir path = some digest ∧ gitPath path = false ∧
      (((readMatches path = true ∨ ∃ w ∈ c.write, underDir w path = true) ∧ excluded path = false) ∨ path ∈ needed) := by
  unfold copyOf at h
  split at h
  · rename_i s
    refine ⟨h, ?_⟩
    simp only [sends, Bool.or_eq_true, Bool.and_eq_true, List.any_eq_true, Bool.not_eq_true', List.contains_iff_mem] at s
    exact s
  · cases h

/-- C10: the run sends no file in a git directory (`gitPath`: a segment some host reads as `.git`),
whatever the confinement's patterns and directories, the values filled in for the task call,
and the files the launch needs. -/
theorem copy_no_git {readMatches excluded : String → Bool} {c : Confinement} {needed : List String} {dir : Dir}
    {path : String} (git : gitPath path = true) : copyOf readMatches excluded c needed dir path = none := by
  simp [copyOf, sends, git]

/-- C10: a file the run does not send is in no copy. -/
theorem copy_hidden {readMatches excluded : String → Bool} {c : Confinement} {needed : List String} {dir : Dir}
    {path : String} (hidden : sends readMatches excluded c needed path = false) :
    copyOf readMatches excluded c needed dir path = none := by
  simp [copyOf, hidden]

/-- C10: the copy that `Mirror` makes for a confined launch, from what the run sends, holds no
file at a path the run does not send. -/
theorem begin_hidden {readMatches excluded : String → Bool} {c : Confinement} {needed : List String} {dir : Dir}
    {path : String} (hidden : sends readMatches excluded c needed path = false) (s : MirrorState) (workspace : String)
    {copy : Copy} (mem : copy ∈ (s.begin (copyOf readMatches excluded c needed dir) workspace).copies)
    (mine : copy.workspace = workspace) : copy.before path = none := by
  simp only [MirrorState.begin, List.mem_cons, List.mem_filter] at mem
  rcases mem with rfl | ⟨_, other⟩
  · exact copy_hidden hidden
  · simp [mine] at other

/-- C10: when the run's working directory is on the worker's host and among what a plan hides,
no path in it shows anything of the host: only what is no path of the host (the launch's new
`/tmp`, `/proc` or `/dev`, or a link's name) could lie over it. -/
theorem Plan.hidden_unmounted {f : List Mechanism} {i : ConfineInput} {pl : Plan} (ok : compile f i = .ok pl)
    {origin : HostPath} (hid : origin ∈ i.hidden) {p : HostPath} (under : origin <+: p) {b : Bind}
    (v : view pl.binds p = some b) : b.mode.host = false :=
  (Plan.apart_worker ok hid).2.1 p under b v

/-- info: 'Contraagent.begin_hidden' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms begin_hidden

end Contraagent
