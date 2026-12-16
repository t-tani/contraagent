import Contraagent.Execution.Changes

/-!
# What comes back from a worker's copy of a working directory

What `Mirror` of `src/contraagent/_internal/remote/mirror.py` decides: which of the changes a
worker reports of its copy of a task's working directory are written to the directory itself
(`writeBack`), and when (`finish`).

An attempt of a task on a worker works in a copy of the task's working directory, made as the
attempt starts (`begin`). When the attempt ends, the worker reports what changed in the copy.
The worker runs where the task's coding agent has a shell, so its report may say anything: a
path outside the task's `changes` patterns, a path that leaves the directory, a file the
attempt never wrote. Only an attempt that ended ok, or one of a kind that keeps a failed
attempt's changes, is written back; of its report, only a change of a path that stays in the
directory (`safePath`) and that the task's patterns declare is written, none when the attempt is
of a kind with a confinement and one of those paths goes into a git directory (`gitPath`), and
none when a file it would write changed in the directory since the copy was made: a write that would overwrite
a change made since the copy is refused, not merged. That check compares the files an attempt
writes, not those it read, so it gives snapshot isolation (the first write-back wins), not the
serial order that the validation of Kung and Robinson (1981) gives: an attempt may have read
a file that another task changed meanwhile, as two tasks that run at once in one directory may
today.

A function here is one method of the code. It takes what the method reads from outside: the
directory's content (`Dir`), whether the file system takes two paths for one file
(`sameFile`: one path, or two that differ in case on a file system that tells case apart by
nothing), and whether the task's patterns declare a path (`declared`: `matcher` and
`excluded` of `execution/changes.py`). Left out: the files' contents, which travel by their
digests; how the copy is brought to the directory's content (the files sent by digest),
which decides what the agent sees and nothing of what comes back; symbolic links, which the
code does not write through; the outputs of the task, which the runner fetches by the paths
its call file names; and the time between the check and the writes, which is one step here:
the code holds the directory's lock across both, and a writer outside contraagent (a person's
editor) can still write in between. A write-back of several files is not atomic in the code:
each file is replaced whole, and the journal records a write-back's start and end.
-/

namespace Contraagent

/-- A working directory's content as the code reads it: the digest of each path's file,
`none` where there is no file. -/
abbrev Dir := String → Option String

/-- A change a worker reports of one path of its copy (`Change`): the digest of the file it
left there, `none` for a file it removed. -/
structure Change where
  path : String
  digest : Option String
  deriving DecidableEq, Repr

/-- How a write-back ended: its changes were written (the paths written, and those of the
report left out, not declared or leaving the directory); refused, the attempt being of a kind
with a confinement and changing paths in a git directory (`intoGit`, those paths); refused, a
file it would write having changed in the directory since the copy was made; dropped, the
attempt having failed; or there was no copy of that name to write back. -/
inductive WriteBack where
  | written (paths : List String) (ignored : List String)
  | intoGit (paths : List String)
  | refused (path : String)
  | dropped
  | unknown
  deriving DecidableEq, Repr

/-- A path's segments, between `/`. -/
def segmentsOf (path : String) : List (List Char) :=
  (path.splitOn "/").map String.toList

/-- Whether a path a worker reports stays in the working directory (`_safe`): relative, with
`/` between its segments, no `\`, and no segment that is empty, `.` or `..`. -/
def safePath (path : String) : Bool :=
  !path.startsWith "/" && !path.contains '\\' &&
    (path.splitOn "/").all fun seg => seg != "" && seg != "." && seg != ".."

/-- The code points HFS+ leaves out of a name (git's `next_hfs_char`). -/
def hfsIgnored : List Nat :=
  [0x200c, 0x200d, 0x200e, 0x200f, 0x202a, 0x202b, 0x202c, 0x202d, 0x202e, 0x206a, 0x206b, 0x206c, 0x206d,
   0x206e, 0x206f, 0xfeff]

/-- Whether a name is `.git` to NTFS (git's `is_ntfs_dotgit`): `.git` or its short name `git~1`,
in any case, followed by nothing but dots and spaces up to its end or a `:` (a stream). -/
def ntfsGit (name : List Char) : Bool :=
  match name.map Char.toLower with
  | '.' :: 'g' :: 'i' :: 't' :: rest => (rest.takeWhile (· != ':')).all fun c => c == '.' || c == ' '
  | 'g' :: 'i' :: 't' :: '~' :: '1' :: rest => (rest.takeWhile (· != ':')).all fun c => c == '.' || c == ' '
  | _ => false

/-- Whether a name is `.git` to HFS+ (git's `is_hfs_dotgit`): `.git`, in any case, once the
code points HFS+ leaves out are. -/
def hfsGit (name : List Char) : Bool :=
  ((name.filter fun c => !hfsIgnored.contains c.toNat).map Char.toLower) == ['.', 'g', 'i', 't']

/-- Whether a name is a git directory's in a form some host reads as `.git` (`git_name`): to
NTFS or to HFS+, in any case. -/
def gitName (name : String) : Bool :=
  ntfsGit name.toList || hfsGit name.toList

/-- Whether a path goes into a git directory (`git_path`): one of its segments is a git
directory's name (`gitName`). Its hooks and its config would run outside any confinement. -/
def gitPath (path : String) : Bool :=
  (path.splitOn "/").any gitName

/-- The directory after `changes` are written to it in their order: a path the file system
takes for one a change names holds what the last such change left. -/
def applyChanges (sameFile : String → String → Bool) (changes : List Change) (dir : Dir) : Dir :=
  fun q =>
    match changes.reverse.find? (fun ch => sameFile q ch.path) with
    | some ch => ch.digest
    | none => dir q

/-- The changes of a report that are written back: of a path that stays in the directory and
that the task's patterns declare. -/
def keptChanges (declared : String → Bool) (changes : List Change) : List Change :=
  changes.filter fun ch => safePath ch.path && declared ch.path

/-- The paths of a report that are left out. -/
def ignoredPaths (declared : String → Bool) (changes : List Change) : List String :=
  (changes.filter fun ch => !(safePath ch.path && declared ch.path)).map (·.path)

/-- The paths of the kept changes that go into a git directory. -/
def gitPaths (declared : String → Bool) (changes : List Change) : List String :=
  ((keptChanges declared changes).filter fun ch => gitPath ch.path).map (·.path)

/-- `write_back(before, changes)` on the directory as it is now (`dir`): nothing unless the
attempt's changes are to be written (`write`); nothing, the paths named, when the attempt is of
a kind with a confinement (`confined`) and a kept change goes into a git directory; else the
changes kept (`keptChanges`), unless one of their paths no longer holds what it held when the
copy was made (`before`). -/
def writeBack (sameFile : String → String → Bool) (declared : String → Bool) (before dir : Dir) (write confined : Bool)
    (changes : List Change) : WriteBack × Dir :=
  if !write then (.dropped, dir)
  else if confined && !(gitPaths declared changes).isEmpty then (.intoGit (gitPaths declared changes), dir)
  else
    match (keptChanges declared changes).find? (fun ch => dir ch.path != before ch.path) with
    | some ch => (.refused ch.path, dir)
    | none =>
      (.written ((keptChanges declared changes).map (·.path)) (ignoredPaths declared changes),
        applyChanges sameFile (keptChanges declared changes) dir)

/-- A copy made of a working directory for one attempt, under the name of the attempt's copy
on the worker (`workspace`): the directory as it was then. -/
structure Copy where
  workspace : String
  before : Dir

/-- The copies whose attempts have not ended, the latest first, and how each write-back
ended, the latest first. -/
structure MirrorState where
  copies : List Copy := []
  log : List (String × WriteBack) := []

namespace MirrorState

/-- `begin(workspace)`: a copy of the directory as it is now, for an attempt that starts. -/
def begin (dir : Dir) (workspace : String) (s : MirrorState) : MirrorState :=
  { s with copies := ⟨workspace, dir⟩ :: s.copies.filter (·.workspace != workspace) }

/-- `finish(workspace, ok, changes)`: the attempt of a copy ended, `ok` or not, and the
worker reported `changes`. The copy is written back (`writeBack`), when the attempt ended ok
or its kind keeps a failed attempt's changes, and is then gone. A name with no copy writes
nothing. `confined`: the attempt's kind has a confinement. -/
def finish (sameFile : String → String → Bool) (declared : String → Bool) (dir : Dir) (workspace : String)
    (ok keepsFailed confined : Bool) (changes : List Change) (s : MirrorState) : WriteBack × Dir × MirrorState :=
  match s.copies.find? (·.workspace == workspace) with
  | none => (.unknown, dir, { s with log := (workspace, .unknown) :: s.log })
  | some copy =>
    ((writeBack sameFile declared copy.before dir (ok || keepsFailed) confined changes).1,
      (writeBack sameFile declared copy.before dir (ok || keepsFailed) confined changes).2,
      { copies := s.copies.filter (·.workspace != workspace),
        log := (workspace, (writeBack sameFile declared copy.before dir (ok || keepsFailed) confined changes).1) :: s.log })

end MirrorState

end Contraagent
