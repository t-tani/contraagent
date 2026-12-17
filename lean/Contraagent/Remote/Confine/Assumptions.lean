import Contraagent.Remote.Confine

/-!
# What the proofs of a confined launch assume

The theorems about a confined launch take these as hypotheses, under their names in the
design (H1 to H7 and H9; H8 is proved of the worker's check). None is an axiom: a theorem that needs one says so in its type.

* `KernelEnforces` (H1): the kernel enforces the plan and passes it on to every process of
  the launch.
* `MeasuredAsSeen` (H2): the mechanisms the worker measured are those in force for the
  launch's child.
* `NoOutsideActs` (H3): no process outside the confinement acts for the launch.
* `EgressResolves` (H4): the egress resolves names and tells the host's own addresses right.
* `BwrapMounts` (H5): bubblewrap makes the mounts it is given, and no other: each group of its
  mount arguments is one mount of the plan, in the plan's order (`/proc`, `/dev` and the links
  among them), and a mount of the kind shows the file the worker identified at its path of the
  host: the worker opened a descriptor of it entry by entry from the root, through no link
  (`confined.hold`), and gives bubblewrap that descriptor (`--ro-bind-fd`); a held descriptor is
  of a regular file or a directory, never of a link, which bubblewrap would follow (the worker
  refuses the launch otherwise), so a rename on the
  host after that changes nothing the launch sees; and the identities the worker judges
  (`file`) are those of the descriptors it opened at each step. A directory it makes above a mount names the next name of each mount below it and
  no other (`listing`), as `tests/test_confined.py` and the canary's item 17 check.
* `WorkerAsInstalled` (H6): the worker that said hello runs the code as it was installed, so
  its hello says what its canary saw.
* `OnePathPerFile` (H7): inside a path the plan shows whole, a path names its file and only it: no
  hard link or bind mount below a shown path names a hidden file. `file` is a path's device and
  inode as the worker's walk found it, which H5 makes the file the launch sees there.
* `ShownApartByFile` (H8): no path the plan shows whole, and no directory above one but a hole's
  own hidden path, is a hidden path itself by its device and inode. This is no assumption: the
  worker's check (`apartByFile`, `confined.apart_by_file`) proves it of the identities it observed
  (`apartByFile_apart`), and `file` is those identities: of each path the kind shows and each
  directory above it, the device and inode of the descriptor the worker opened at that step as
  it opened the path entry by entry from the root (`confined.hold`), the one it mounts (H5).
* `NoHiddenAlias` (H9): no path the plan shows whole, and no directory above one, is the file of a
  path in a hidden one, below it. In a directory it walks, the worker shows no regular file with
  another name and no mount's root (`confined.assemble`, tested), so no entry it shows from a walk
  is such an alias; what H9 assumes is that the host made none outside every walked directory: a
  bind mount or a hard link of something in a hidden path at a path `read` names, or in a
  directory shown whole. A limit of the confinement, beside H7.
-/

namespace Contraagent

/-- H1: the kernel enforces a launch's plan and passes it on. When every mechanism is in force
for the launch's child (`child`), each process of the launch (`procs`) descends from its first
process (it keeps the mounts, the namespaces and the Landlock layers, and may only add layers),
and the kernel lets a process make an access (`kernel`) only when its restriction allows it.
The kernel judges a path once it resolved it, as `HostPath` has it. -/
def KernelEnforces (child : List Mechanism) (kernel : Restriction → Access → Bool) (root : Restriction)
    (procs : List Restriction) : Prop :=
  (∀ m, m ∈ child) → (∀ r ∈ procs, Descends root r) ∧ ∀ r ∈ procs, ∀ a, kernel r a = true → r.allows a = true

/-- H2: what the canary measured is what the launch's child sees: each mechanism the hello
reports is in force for it. -/
def MeasuredAsSeen (hello : Hello) (child : List Mechanism) : Prop :=
  ∀ m ∈ hello.features, m ∈ child

/-- H3: no process outside the confinement acts for the launch: of the acts a process outside
would make at the launch's request (`relays`), there are none. -/
def NoOutsideActs {α : Type} (relays : α → Bool) : Prop :=
  ∀ a, relays a = false

/-- H4: the egress resolves a name to addresses the name has (`dns`), and the host's own
addresses (`hostOwn`) are among those it refuses (`own`). -/
def EgressResolves (resolve dns : String → List Address) (own hostOwn : List Address) : Prop :=
  (∀ name, ∀ a ∈ resolve name, a ∈ dns name) ∧ ∀ a ∈ hostOwn, a ∈ own

/-- H5: bubblewrap makes the mounts it is given and no other: the launch's first process sees the
plan's mounts (`made`), the new `/proc` and `/dev` and the links among them, and at the path of
a mount of the kind the path of the host it names (`Mode.mounted`); a directory it makes above a
mount names what `listing` gives. The worker gives it one
group of mount arguments for each mount of the plan, in the plan's order, and none else
(`tests/test_confined.py` checks the arguments). -/
def BwrapMounts (pl : Plan) (made : List Bind) : Prop :=
  made = pl.binds

/-- H6: the worker that said hello runs the code as installed: its hello is what its canary
saw (`seen`). -/
def WorkerAsInstalled (hello seen : Hello) : Prop :=
  hello = seen

/-- H7: inside a path the plan shows whole (a shared path or one of the launch's own), a path names
its file and only it: a path below one that names the file of a hidden path (`file`, its device
and inode as the worker's walk found it) is hidden too, so no hard link or bind mount below a
shown path names a hidden file. What lies at a shown path itself, and above it, is H8's and H9's. -/
def OnePathPerFile (file : HostPath → Nat) (i : ConfineInput) : Prop :=
  ∀ s ∈ i.shared ++ i.own, ∀ q, s <+: q → q ≠ s → ∀ p, file p = file q → hiddenAt i.hide i.holes p = true →
    hiddenAt i.hide i.holes q = true

/-- H8: no path the plan shows whole (a shared path or one of the launch's own), and no directory
above one but a hole's own hidden path (the directory just above a hole), is a hidden path itself
by its device and inode (`file`, as the worker observed them). `apartByFile_apart` proves it of the
worker's check. -/
def ShownApartByFile (file : HostPath → Nat) (i : ConfineInput) : Prop :=
  ∀ s ∈ i.shared ++ i.own, ∀ a, a <+: s → ¬ (s ∈ i.holes ∧ a.length + 1 = s.length) → ∀ h ∈ i.hide, file a ≠ file h

/-- H9: no path the plan shows whole (a shared path or one of the launch's own), and no directory
above one but a hole's own hidden path, is the file of a path in a hidden one, below it (`file`, its
device and inode). Of an entry of a directory the worker walks, the worker makes it so (it shows no
file with another name and no mount's root); what this assumes is that the host made no such alias
outside every walked directory. -/
def NoHiddenAlias (file : HostPath → Nat) (i : ConfineInput) : Prop :=
  ∀ s ∈ i.shared ++ i.own, ∀ a, a <+: s → ¬ (s ∈ i.holes ∧ a.length + 1 = s.length) → ∀ h ∈ i.hide, ∀ p, h <+: p → p ≠ h →
    file a ≠ file p

end Contraagent
