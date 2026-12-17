import Contraagent.Remote.Confine.Plan

/-!
# A hidden file does not leave the run's host

C10, of what the run sends a worker for a confined launch (`sends`, `copyOf`, `frame`) and of
the copy that `Mirror` keeps of it:

* `copy_within`: the run sends a file of the working directory only when it is in no git
  directory, and a `read` pattern matches it or it is under a `write` directory and the worker's
  `exclude` leaves it in; and it sends it as it is.
* `copy_no_git`: no file of a confined launch's copy is in a git directory, by its place in the
  copy or by its path on the run's host, in any form some host reads as `.git`, nor is the run's
  config file or a file of its runs directory but its own run's, whatever the
  patterns, the values filled in for the task call, the files the launch needs (its call file,
  input and output files, plugin directories, settings and context files) and the files of the
  working directory; `frame_within`: the copy holds what the launch needs and what `sends` lets
  through, and nothing else; `copy_leaves_out`: of the runs directory and the config file, a
  copy holds only the launch's own call file and its run's outputs (`leftOut`).
* `copy_hidden`, `begin_hidden`: a file it does not send is in no copy, and the copy `Mirror`
  makes for the launch holds no file at its path.
* `Plan.hidden_unmounted`: no plan shows the run's working directory itself, when it is on the
  worker's host and among what the plan hides: the launch sees its files through the copy alone.

These hold whatever the worker does: the run decides what it sends.
-/

namespace Contraagent

/-- C10: the run sends a file of the working directory only when it is in no git directory, and
a `read` pattern matches it or it is under a `write` directory and `exclude` leaves it in; and it
sends it as it is. -/
theorem copy_within {readMatches excluded : String → Bool} {c : Confinement} {dir : Dir}
    {path digest : String} (h : copyOf readMatches excluded c dir path = some digest) :
    dir path = some digest ∧ gitPath path = false ∧
      (readMatches path = true ∨ ∃ w ∈ c.write, underDir w path = true) ∧ excluded path = false := by
  unfold copyOf at h
  split at h
  · rename_i s
    refine ⟨h, ?_⟩
    simp only [sends, Bool.or_eq_true, Bool.and_eq_true, List.any_eq_true, Bool.not_eq_true'] at s
    exact ⟨s.1.1, s.1.2, s.2⟩
  · cases h

/-- C10: a confined launch's copy holds the files the launch needs and the files of the working
directory that `sends` lets through, and nothing else. -/
theorem frame_within {readMatches excluded left : String → Bool} {c : Confinement} {tree : List (String × Shipped)}
    {needed : List Shipped} {f : Shipped} (mem : f ∈ frame readMatches excluded left c tree needed) :
    f ∈ needed ∨ ∃ rel, (rel, f) ∈ tree ∧ sends readMatches excluded c rel = true := by
  simp only [frame, List.mem_filter, List.mem_append, List.mem_map] at mem
  rcases mem.1 with n | ⟨t, tm, rfl⟩
  · exact .inl n
  · exact .inr ⟨t.1, tm.1, tm.2⟩

/-- C10: no file of a confined launch's copy is in a git directory (`gitPath`: a segment some host
reads as `.git`), by its place in the copy or by its path on the run's host, nor is one the run
leaves out of every copy (`left`: its config file and the files of its runs directory but its own
run's), whatever the confinement's patterns and directories, the values filled in for the task
call, the files the launch needs (its call file, its input and output files, its plugin
directories, its settings and context files) and the files of the working directory: every file
of the copy passes `ships`. -/
theorem copy_no_git {readMatches excluded left : String → Bool} {c : Confinement} {tree : List (String × Shipped)}
    {needed : List Shipped} {f : Shipped} (mem : f ∈ frame readMatches excluded left c tree needed) :
    gitPath f.copy = false ∧ gitPath f.source = false ∧ left f.source = false := by
  have := (List.mem_filter.mp mem).2
  simp only [ships, Bool.and_eq_true, Bool.not_eq_true'] at this
  exact ⟨this.1.1, this.1.2, this.2⟩

/-- C10: of the runs directory and the config file, a copy holds only the launch's own call file and
its run's outputs: a file of the copy is neither a path of `leaves.left` (the runs directory, the
config file) nor under one, unless it is the launch's own call file or lies under its run's
`out/`, whatever else the run's own directory holds (its journal, records, transcripts, emitted
rows, notices and other tasks' call files) and whatever the input files name. -/
theorem copy_leaves_out {readMatches excluded : String → Bool} {under same : String → String → Bool} {l : Leaves}
    {c : Confinement} {tree : List (String × Shipped)} {needed : List Shipped} {f : Shipped}
    (mem : f ∈ frame readMatches excluded (leftOut under same l) c tree needed) {d : String} (dm : d ∈ l.left)
    (at_d : same f.source d = true ∨ under d f.source = true) :
    same f.source l.call = true ∨ under l.out f.source = true := by
  have kept := (copy_no_git mem).2.2
  simp only [leftOut, Bool.and_eq_false_iff, Bool.not_eq_false', List.any_eq_false, Bool.or_eq_true] at kept
  rcases kept with (call | out) | none
  · exact .inl call
  · exact .inr out
  · exact absurd at_d (by simpa using none d dm)

/-- C10: a file the run does not send is in no copy. -/
theorem copy_hidden {readMatches excluded : String → Bool} {c : Confinement} {dir : Dir}
    {path : String} (hidden : sends readMatches excluded c path = false) :
    copyOf readMatches excluded c dir path = none := by
  simp [copyOf, hidden]

/-- C10: the copy that `Mirror` makes for a confined launch, from what the run sends, holds no
file at a path the run does not send. -/
theorem begin_hidden {readMatches excluded : String → Bool} {c : Confinement} {dir : Dir}
    {path : String} (hidden : sends readMatches excluded c path = false) (s : MirrorState) (workspace : String)
    {copy : Copy} (mem : copy ∈ (s.begin (copyOf readMatches excluded c dir) workspace).copies)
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

/-- info: 'Contraagent.copy_no_git' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms copy_no_git

end Contraagent
