import Contraagent.Remote.Confine

/-!
# What the proofs of a confined launch assume

The theorems about a confined launch take these as hypotheses, under their names in the
design (H1 to H7). None is an axiom: a theorem that needs one says so in its type.

* `KernelEnforces` (H1): the kernel enforces the plan and passes it on to every process of
  the launch.
* `MeasuredAsSeen` (H2): the mechanisms the worker measured are those in force for the
  launch's child.
* `NoOutsideActs` (H3): no process outside the confinement acts for the launch.
* `EgressResolves` (H4): the egress resolves names and tells the host's own addresses right.
* `BwrapMounts` (H5): bubblewrap makes the mounts it is given, and no other: each group of its
  mount arguments is one mount of the plan, in the plan's order (`/proc`, `/dev` and the links
  among them), and a mount of the kind shows its path of the host (`--ro-bind` from it). A
  directory it makes above a mount names the next name of each mount below it and no other
  (`listing`), as `tests/test_confined.py` and the canary's item 17 check.
* `WorkerAsInstalled` (H6): the worker that said hello runs the code as it was installed, so
  its hello says what its canary saw.
* `OnePathPerFile` (H7): a path of the worker's host names its file and only it. The plan takes
  the paths the kind shows (`kindRead`), hides (`hide`) and fills holes in (`holes`), and the
  directories a launch may list (`listable`), as the worker built them: it found each hidden path
  by its device and inode in the listing of the directory that holds it (`confined.assemble`,
  tested and not proved). The plan keeps a hidden path unread by its path; a hard link or a bind
  mount on the host that names a hidden file at a path the plan shows would show it again.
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

/-- H7: a path of the worker's host names its file and only it: two paths that name one file
(`file`, its device and inode) are hidden alike, so no hard link or bind mount names a hidden file
at another path. The worker finds the paths the kind hides by their device and inode, and builds
`kindRead`, `holes` and `listable`, which the description takes as given. -/
def OnePathPerFile (file : HostPath → Nat) (i : ConfineInput) : Prop :=
  ∀ p q, file p = file q → hiddenAt i.hide i.holes p = true → hiddenAt i.hide i.holes q = true

end Contraagent
