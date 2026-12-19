import Contraagent.Remote.Mirror
import Contraagent.Routing.Router

/-!
# A confined launch

What `src/contraagent/_internal/remote/confine.py` decides of a kind's confinement: which files
of the working directory the run sends a worker (`sends`), and the one refusal every file of a
launch's copy passes (`ships`, `frame`); the plan a worker builds for a
launch (`compile`): what it mounts read-only or writable over an empty root, the Landlock rules,
the namespaces, the variables and the names its egress lets through; what the egress answers
a request (`egress`); what the canary checks and the verdict it gives (`Hello.why`); when a
worker refuses a confined launch (`prepare`) and when the run does (`admits`); what
`contraagent check` and the run's start refuse (`checkProblems`, `startProblems`); and what the
worker writes back of a launch's copy of its login (`settleLogin`).

A confinement lists what a kind's coding agent may read, write and connect to; whatever it
does not list does not exist for the agent. The run keeps the hidden files of the working
directory: it sends a worker only the files the confinement shows and those the launch needs.
The worker keeps the rest of its host: a plan mounts nothing but the worker's shared paths
(system directories, the coding agent's and the worker's installs, the worker's `read`, the
paths of its host the kind shows), the launch's copy, its state directory, a new `/tmp`, the
kind's mounts (a path of the host the kind shows, read-only at a path under the copy) and the
directory of the launch's sockets (its
egress's, and the one its MCP server and notice hooks send their requests to the run through,
`Remote/Client.lean`), besides what no path of the worker's host is: a new `/proc` of the launch's own PID namespace, a new `/dev`
with bubblewrap's devices, and the links of the worker's host that lead into a shared path, apart
from every shared path (`/bin` to `/usr/bin`, and those on the way from the worker's Python to
its installation, `bwrap.host`). Paths are those of the worker's host, and a plan mounts each at its own path,
but a mount of the kind, which shows its path of the host at a path under the copy.

A kind's `hide` leaves paths of the worker's host out of those its `read` shows, and always wins:
nothing under a hidden path is shown but in a hole, a path one entry below a hidden path that the
kind's `read` names with a field of the task call (`/srv/p/sessions/{unit}`), filled in
(`holes`, `hiddenAt`). The worker shows, in place of a path of `read` that holds a hidden path,
each entry of each directory on the way to it but the hidden one (`kindRead`). The directories
bubblewrap makes above a path the kind shows, up to the path of the worker's `read` or `offer`
that holds it, can be listed: a Landlock rule lets a process list beneath each and read no file
there (`Right.list`), and bubblewrap's directory names only what lies on the way to a mount
(`listing`). So the mounts keep a hidden path's names out of a listing, and the mounts and the
Landlock rules alone each keep its files from being read.

A function here is one method of the code. It takes what the method reads from outside: the
mechanisms the worker measured (`features`), the paths the worker chose, what the coding
agent's backend needs (`Needs`), whether a pattern of `read` matches a path, the answers of
DNS, the canary's outcomes, and, of each route of a kind, whether its backend can run it
confined and the types of its credential (`RouteFacts`). Left out: how the code matches a `read` pattern (`changes.py`'s
matcher, an argument here, as `declared` is in `Mirror`); the spelling of bubblewrap's
arguments (one group per mount of a plan, in its order: `BwrapMounts`), the seccomp program, the inner program that applies Landlock and relays to the
egress, and the uid a launch runs as; the bytes of an egress request and the copy of the
connection it passes; how the egress folds a name's case and a final dot; a file's content
and the check after a launch that the read-only files still hold it; what a hello tells of its
host beside the canary (`HostFacts`: the kernel, bubblewrap's version, the Landlock ABI, the
settings of user namespaces, why the canary gave no outcome), on which nothing is decided but that
a worker whose bubblewrap is older than 0.9 runs no canary, so its hello holds no outcome; the
pid the canary signals from inside, which the worker picks so that no process inside has it;
which of the coding agent's install paths a worker mounts when one lies in another or in a
system directory; how the worker resolves the paths of its host a kind shows and checks them
again against its `read` and `offer` (`confined.kind_paths`), and refuses a launch when a socket lies under
one of them or under the worker's `read` (`confined.socket_under`); which directories the
backend names as its coding agent's add-ons and secrets, and the links in an add-on the worker
follows to a path it offers (`confined.add_on_paths`); the records a run keeps
(`workers.jsonl`, `launches.jsonl`); the words
of a refusal; and how a backend reads a login file (`parse`, an argument of `settleLogin`), and
the lock and the replacing of the file that make a write-back one step; and how the worker lists a
directory of its host to show each entry of it but one the kind hides, which it finds by its
device and inode, and resolves a path of its host (`through_no_link` takes both answers), which
`OnePathPerFile` (H7) and `ShownApartByFile` (H8) name; and how the run finds the files it
leaves out of every copy by their device and inode (`left`, an argument of `ships`).
-/

namespace Contraagent

/-- A path of the worker's host by its segments, as the kernel compares paths once it resolved
them: absolute, with no `.`, `..` or symbolic link left. Every path a plan names is so: the
worker resolves each path a kind or its own `read` shows (`throughNoLink`), and its own
directory once as it starts. A launch is shown a path of the host there, where its links lead,
and not at a path written through a link, unless a path it is shown holds that link. -/
abbrev HostPath := List String

/-- Whether two paths share no file: neither is the other or under it. -/
def pathsApart (a b : HostPath) : Bool :=
  !a.isPrefixOf b && !b.isPrefixOf a

/-- A path as a variable gives it. -/
def renderPath (p : HostPath) : String :=
  "/" ++ "/".intercalate p

/-- A kind's confinement (`Confinement`), the config applied: what it shows read-only (`read`:
files of the working directory, patterns that `changes` would read alike, and paths of the
worker's host, absolute), its directories shown writable (`write`), the names a launch may
connect to (`network`), the paths of the worker's host it shows read-only under the working
directory (`mount`: each a path of the working directory and the host's path it shows there),
and the paths of the worker's host it leaves out of what `read` shows (`hide`). A path but a
mount's path in the working directory and a hidden one may name `{unit}`, `{key}` and `{kind}`,
which a launch sees filled in (`fillPath`); the check reads such a path by its declared parent. -/
structure Confinement where
  read : List String := []
  write : List String := []
  network : List String := []
  mount : List (String × String) := []
  hide : List String := []
  deriving DecidableEq, Repr

/-- A mechanism that a plan rests on, as the canary checks it: the mount namespace (read-only,
writable and hidden paths), Landlock, the egress, the network namespace, the PID namespace,
the user namespace that no process inside may make again, seccomp with `no_new_privs`, and a
new session with the descriptors and variables the plan gives. -/
inductive Mechanism where
  | mount
  | landlock
  | egress
  | network
  | pid
  | userns
  | seccomp
  | session
  deriving DecidableEq, Repr

/-- Every mechanism: a plan needs them all. -/
def Mechanism.all : List Mechanism :=
  [.mount, .landlock, .egress, .network, .pid, .userns, .seccomp, .session]

/-- What a coding agent's backend gives for a confined launch (`Backend.confined(launch)`):
the paths of its install, shown read-only; the variables it adds; the names its route uses
(the model's API and the login's); and the files of the worker's host that hold its secrets
(`secrets`: its logins, its settings and config files), which no plan shows. A backend that
gives none cannot run confined. -/
structure Needs where
  install : List HostPath := []
  env : List (String × String) := []
  names : List String := []
  secrets : List HostPath := []
  deriving DecidableEq, Repr

/-- The variables that name a coding agent's state directories, with the folder of the
launch's state directory each names (`HOME` names the state directory itself for every agent;
agy keeps its state in `HOME` alone). -/
def stateVariables : String → List (String × HostPath)
  | "claude" => [("CLAUDE_CONFIG_DIR", [])]
  | "codex" => [("CODEX_HOME", [])]
  | "opencode" =>
    [("XDG_CONFIG_HOME", ["config"]), ("XDG_DATA_HOME", ["data"]), ("XDG_STATE_HOME", ["state"]),
      ("XDG_CACHE_HOME", ["cache"])]
  | "pi" => [("PI_CODING_AGENT_DIR", [])]
  | "omp" => [("PI_CODING_AGENT_DIR", ["agent"]), ("PI_NATIVES_DIR", ["natives"])]
  | _ => []

/-- What a worker builds a launch's plan from. Of the launch: its coding agent, its copy of the
working directory, the confinement's `write`, and the output files' directories and the
session directory under the copy (`outputs`), the files of the copy shown read-only (those
`read` matches, the input files, the call file, the plugin and the settings), its state
directory, the directory of its sockets (`socket`), the confinement's `network`, its variables
(the credential's, `Pipeline(env=)`'s and the run's own), its working directory under the
copy (`workdir`), the paths of the worker's host its kind shows read-only (`kindRead`: those
of its `read` and its mounts' paths), its mounts (`mounts`: each a path under the copy and
the path of the worker's host it shows there), and the add-ons of its coding agent that its
kind asks for (`addOns`: the directories of the worker's host where the coding agent keeps
them, and the paths their links lead to that the worker offers), shown read-only at their
own path, where links of the state directory lead; the paths of the worker's host the kind hides
(`hide`), the holes in them its `read` fills in for the task call (`holes`), and the directories
a launch may list (`listable`).
Of the worker: the directory that holds its records and its copies (`home`), `/tmp`, `/proc`
and `/dev` (each made new), the links of its host that lead into a shared path, apart from every
shared path (`links`: each link's path and the path it leads to: those at the root, and those on
the way from the worker's Python to its installation), what no plan shows (`hidden`: the file
of records and the run's working directory, and with them the backend's `secrets`), its
system directories, its `read` and `network`, and the loopback port of the relay to the
egress. -/
structure ConfineInput where
  agent : String
  copy : HostPath
  write : List HostPath := []
  outputs : List HostPath := []
  readOnly : List HostPath := []
  state : HostPath
  socket : HostPath
  tmp : HostPath := ["tmp"]
  proc : HostPath := ["proc"]
  dev : HostPath := ["dev"]
  links : List (HostPath × HostPath) := []
  workdir : HostPath := []
  home : HostPath
  hidden : List HostPath := []
  system : List HostPath := []
  workerRead : List HostPath := []
  kindRead : List HostPath := []
  mounts : List (HostPath × HostPath) := []
  addOns : List HostPath := []
  hide : List HostPath := []
  holes : List HostPath := []
  listable : List HostPath := []
  needs : Needs := {}
  network : List String := []
  workerNetwork : List String := []
  credentialEnv : List (String × String) := []
  pipelineEnv : List (String × String) := []
  runEnv : List (String × String) := []
  port : Nat := 0
  deriving DecidableEq, Repr

/-- How a plan mounts a path: read-only, writable, as a new empty file system, as the directory
of the launch's sockets (read-only), as a new `/proc` of the launch's own PID namespace, as a new `/dev` with bubblewrap's
devices (`null`, `zero`, `full`, `random`, `urandom`, `tty`, and a new `shm`), as a link
to a path (`target`), or read-only, showing another path of the worker's host (`source`). -/
inductive Mode where
  | readOnly
  | writable
  | fresh
  | egress
  | proc
  | dev
  | link (target : HostPath)
  | mounted (source : HostPath)
  deriving DecidableEq, Repr

/-- Whether a mount shows a path of the worker's host: a new file system (`/tmp`, `/proc`,
`/dev`) and a link's name do not. -/
def Mode.host : Mode → Bool
  | .readOnly | .writable | .egress | .mounted _ => true
  | .fresh | .proc | .dev | .link _ => false

/-- Whether a mount shows a path of the worker's host read-only, its own or another. -/
def Mode.readOnlyMount : Mode → Bool
  | .readOnly | .mounted _ => true
  | _ => false

/-- One mount of a plan, at the path it mounts. -/
structure Bind where
  path : HostPath
  mode : Mode
  deriving DecidableEq, Repr

/-- What a Landlock rule lets a process do beneath its path: read (and run) files and list
directories, read and write, or list directories alone and read no file (`list`). -/
inductive Right where
  | read
  | write
  | list
  deriving DecidableEq, Repr

/-- One Landlock rule: the accesses beneath a path. -/
structure Rule where
  path : HostPath
  right : Right
  deriving DecidableEq, Repr

/-- A namespace a plan gives the launch its own of. -/
inductive Namespace where
  | user
  | mount
  | pid
  | net
  | ipc
  | uts
  deriving DecidableEq, Repr

/-- A launch's plan: the mounts in bubblewrap's order over an empty root, the Landlock rules the
inner program applies, the system calls seccomp refuses, the names the egress lets through, the
variables, the namespaces, the descriptors the launch keeps, and its working directory. -/
structure Plan where
  binds : List Bind
  rules : List Rule
  seccomp : List String
  names : List String
  env : List (String × String)
  namespaces : List Namespace
  fds : List Nat
  cwd : HostPath
  deriving DecidableEq, Repr

/-- The system calls a plan's seccomp filter refuses: those that pass around the namespaces. -/
def refusedCalls : List String :=
  ["io_uring_setup", "io_uring_enter", "io_uring_register", "socket(AF_VSOCK)", "bpf",
    "perf_event_open", "userfaultfd", "keyctl", "add_key", "request_key"]

/-- The variables that send a launch's HTTP through the relay to its egress. -/
def egressEnv (port : Nat) : List (String × String) :=
  let url := s!"http://127.0.0.1:{port}"
  [("HTTPS_PROXY", url), ("HTTP_PROXY", url), ("https_proxy", url), ("http_proxy", url)]

/-- Whether the kind hides a path of the worker's host (`hidden_at`): a hidden path (`hide`) is the
path or above it, and no hole is (`holes`). -/
def hiddenAt (hide holes : List HostPath) (p : HostPath) : Bool :=
  hide.any (·.isPrefixOf p) && !holes.any (·.isPrefixOf p)

/-- What a listing of a directory names under a list of mounts when no mount shows the directory
itself (bubblewrap made it, above a mount): the next name down of each mount's path below it. -/
def listing (binds : List Bind) (p : HostPath) : List String :=
  binds.filterMap fun b => if p.isPrefixOf b.path then b.path[p.length]? else none

namespace ConfineInput

/-- The paths of the worker's host a launch sees read-only at their own path: the system's, the
coding agent's install, the worker's `read`, its kind's, and the add-ons its kind asks for. -/
def shared (i : ConfineInput) : List HostPath :=
  i.system ++ i.needs.install ++ i.workerRead ++ i.kindRead ++ i.addOns

/-- The shared paths but the kind's own: the system's, the coding agent's install, the worker's
`read` and the add-ons. -/
def others (i : ConfineInput) : List HostPath :=
  i.system ++ i.needs.install ++ i.workerRead ++ i.addOns


/-- The paths of the worker's host no plan shows: the hidden ones and the backend's secrets. -/
def unshown (i : ConfineInput) : List HostPath :=
  i.hidden ++ i.needs.secrets

/-- The launch's own paths on the worker's host. -/
def own (i : ConfineInput) : List HostPath :=
  [i.copy, i.state, i.socket]

/-- The writable directories under the copy. -/
def areas (i : ConfineInput) : List HostPath :=
  i.write ++ i.outputs

/-- What a plan makes that is no path of the worker's host: `/proc`, `/dev` and the links. -/
def entries (i : ConfineInput) : List HostPath :=
  [i.proc, i.dev] ++ i.links.map (·.1)

/-- The mounts, in order: a new `/proc` and `/dev` and the links, the shared paths and the copy
read-only, the writable directories and the state directory writable, a new `/tmp`, each
read-only file again read-only (so a file of the copy shown read-only stays so under a
writable directory), each mount's path of the worker's host read-only at its path under the
copy, and the directory of the launch's sockets. -/
def binds (i : ConfineInput) : List Bind :=
  [⟨i.proc, .proc⟩, ⟨i.dev, .dev⟩] ++ i.links.map (fun l => ⟨l.1, .link l.2⟩) ++ i.shared.map (fun p => ⟨p, .readOnly⟩) ++ [⟨i.copy, .readOnly⟩] ++
    i.areas.map (fun w => ⟨i.copy ++ w, .writable⟩) ++ [⟨i.state, .writable⟩, ⟨i.tmp, .fresh⟩] ++
    i.readOnly.map (fun f => ⟨i.copy ++ f, .readOnly⟩) ++ i.mounts.map (fun m => ⟨i.copy ++ m.1, .mounted m.2⟩) ++
    [⟨i.socket, .egress⟩]

/-- The Landlock rules: reading beneath the shared paths, the copy, the sockets and `/proc`,
writing beneath the writable directories, the state directory, `/tmp` and `/dev`, and listing
beneath each directory a launch may list. -/
def rules (i : ConfineInput) : List Rule :=
  i.shared.map (fun p => ⟨p, .read⟩) ++ [⟨i.copy, .read⟩] ++
    i.areas.map (fun w => ⟨i.copy ++ w, .write⟩) ++
    [⟨i.state, .write⟩, ⟨i.tmp, .write⟩, ⟨i.socket, .read⟩, ⟨i.proc, .read⟩, ⟨i.dev, .write⟩] ++
    i.listable.map (fun d => ⟨d, .list⟩)

/-- The variables, built from nothing of the worker's own: `HOME` and `TMPDIR`, the agent's
state variables, the backend's, the credential's, `Pipeline(env=)`'s, the run's `CONTRAAGENT_*`
and, last, the egress's. -/
def env (i : ConfineInput) : List (String × String) :=
  [("HOME", renderPath i.state), ("TMPDIR", renderPath i.tmp)] ++
    (stateVariables i.agent).map (fun v => (v.1, renderPath (i.state ++ v.2))) ++
    i.needs.env ++ i.credentialEnv ++ i.pipelineEnv ++ i.runEnv.filter (·.1.startsWith "CONTRAAGENT_") ++
    egressEnv i.port

/-- The names the egress lets through: the confinement's, the worker's and the route's. -/
def names (i : ConfineInput) : List String :=
  i.network ++ i.workerNetwork ++ i.needs.names

/-- The plan, before `compile` checks it can be made. -/
def plan (i : ConfineInput) : Plan where
  binds := i.binds
  rules := i.rules
  seccomp := refusedCalls
  names := i.names
  env := i.env
  namespaces := [.user, .mount, .pid, .net, .ipc, .uts]
  fds := [0, 1, 2]
  cwd := i.copy ++ i.workdir

/-- The pairs of paths that must be apart: the launch's own paths, each of them and `/tmp`, each
shared path and the worker's home, `/tmp` and every path no plan shows (`unshown`), each of
these and the launch's own paths, and each mount's path under the copy and each writable
directory. -/
def pairs (i : ConfineInput) : List (HostPath × HostPath) :=
  [(i.copy, i.state), (i.copy, i.socket), (i.state, i.socket)] ++ i.own.map (fun x => (x, i.tmp)) ++
    i.shared.flatMap (fun s => ([i.home, i.tmp] ++ i.unshown).map fun x => (s, x)) ++
    i.unshown.flatMap (fun h => i.own.map fun x => (h, x)) ++
    i.mounts.flatMap (fun m => i.areas.map fun w => (i.copy ++ m.1, i.copy ++ w))

/-- The pairs of paths of what a plan makes that is no path of the worker's host: each of
`/proc`, `/dev` and the links, and the worker's home, `/tmp` and each shared path; `/proc` and
`/dev`; and each link and `/proc` and `/dev`. -/
def entryPairs (i : ConfineInput) : List (HostPath × HostPath) :=
  i.entries.flatMap (fun e => ([i.home, i.tmp] ++ i.shared).map fun x => (e, x)) ++ [(i.proc, i.dev)] ++
    i.links.flatMap (fun l => [(l.1, i.proc), (l.1, i.dev)])

/-- The pairs of a hidden path and a path that must be apart from it: each shared path but the
kind's own, and `/tmp`, the launch's own paths, `/proc`, `/dev` and the links. -/
def hidePairs (i : ConfineInput) : List (HostPath × HostPath) :=
  i.others.flatMap (fun s => i.hide.map fun h => (s, h)) ++
    i.hide.flatMap fun h => ([i.tmp] ++ i.own ++ i.entries).map fun x => (h, x)

/-- Each path of the worker's host the kind shows with each path it hides. -/
def kindHide (i : ConfineInput) : List (HostPath × HostPath) :=
  i.kindRead.flatMap fun k => i.hide.map fun h => (k, h)

/-- A pair of paths placed so that a plan could show what it must not: a path of the launch not
under the worker's home, a link and the path it leads to when that is under no shared path, a
mount's path under the copy and the path it shows when that is under no shared path, a hole that
is not one entry below a hidden path (the hole twice), a path the kind shows and a hidden path
that the shown one holds, or that holds the shown one when that is hidden (`hiddenAt`), or two
paths that must be apart and are not. -/
def misplaced (i : ConfineInput) : Option (HostPath × HostPath) :=
  match i.own.find? (fun x => !i.home.isPrefixOf x) with
  | some x => some (i.home, x)
  | none =>
    match i.links.find? (fun l => !i.shared.any (·.isPrefixOf l.2)) with
    | some l => some l
    | none =>
      match i.mounts.find? (fun m => !i.shared.any (·.isPrefixOf m.2)) with
      | some m => some (i.copy ++ m.1, m.2)
      | none =>
        match i.holes.find? (fun o => !i.hide.any fun h => h.isPrefixOf o && o.length == h.length + 1) with
        | some o => some (o, o)
        | none =>
          match i.kindHide.find? (fun kh => kh.1.isPrefixOf kh.2 || (kh.2.isPrefixOf kh.1 && hiddenAt i.hide i.holes kh.1)) with
          | some kh => some kh
          | none => (i.pairs ++ i.entryPairs ++ i.hidePairs).find? (fun ab => !pathsApart ab.1 ab.2)

/-- What a confinement lets the launch read on the worker's host: what is under a shared path,
the copy (which holds only what the run sent), the state directory or the sockets. -/
def reads (i : ConfineInput) (p : HostPath) : Bool :=
  (i.shared ++ i.own).any (·.isPrefixOf p)

/-- What a confinement lets the launch write on the worker's host: what is under a writable
directory of the copy or the state directory, and under no file shown read-only. -/
def writes (i : ConfineInput) (p : HostPath) : Bool :=
  (i.areas.any (fun w => (i.copy ++ w).isPrefixOf p) || i.state.isPrefixOf p) &&
    !i.readOnly.any (fun f => (i.copy ++ f).isPrefixOf p)

end ConfineInput

/-- An access a process asks of a path: to read it, or to write it. -/
structure Access where
  path : HostPath
  write : Bool
  deriving DecidableEq, Repr

/-- What a plan lets a launch do besides the paths of the worker's host: read under its new
`/proc`, which shows its own PID namespace; read and write under its new `/dev`, which holds
bubblewrap's devices alone; and read a link's name, which leads to a path under a shared one. -/
def ConfineInput.systemPermits (i : ConfineInput) (a : Access) : Bool :=
  (i.proc.isPrefixOf a.path && !a.write) || i.dev.isPrefixOf a.path ||
    (!a.write && i.links.any (·.1.isPrefixOf a.path))

/-- Whether a confinement lets a launch make an access: under `/tmp`, which is the launch's own,
one under `/proc`, `/dev` or a link that `systemPermits`, or one it may read or write on the
worker's host. -/
def ConfineInput.permits (i : ConfineInput) (a : Access) : Bool :=
  i.tmp.isPrefixOf a.path || i.systemPermits a || (if a.write then i.writes a.path else i.reads a.path)

/-- Why a worker cannot make a plan: mechanisms it did not measure, or two paths placed so that
the plan could show what it must not. -/
inductive ConfineError where
  | missing (mechanisms : List Mechanism)
  | misplaced (a b : HostPath)
  deriving DecidableEq, Repr

/-- `compile(features, input)`: the plan of a launch, unless a mechanism it needs is not among
those measured (it is not made weaker) or its paths are misplaced. -/
def compile (features : List Mechanism) (i : ConfineInput) : Except ConfineError Plan :=
  let missing := Mechanism.all.filter (fun m => !features.contains m)
  if !missing.isEmpty then .error (.missing missing)
  else
    match i.misplaced with
    | some ab => .error (.misplaced ab.1 ab.2)
    | none => .ok i.plan

/-! ## What a plan lets a process do -/

/-- What a path shows under a list of mounts (`bwrap` mounts them in order): the last mount at
the path or above it. A path no mount covers does not exist, unless a mount is under it: then
it is a directory that holds the next name down. -/
def view (binds : List Bind) (p : HostPath) : Option Bind :=
  (binds.filter (·.path.isPrefixOf p)).getLast?

/-- Whether a path exists under a list of mounts, as a mount's or as a directory above one. -/
def present (binds : List Bind) (p : HostPath) : Bool :=
  (view binds p).isSome || binds.any (p.isPrefixOf ·.path)

/-- Whether a write at a path lands on the worker's host (not on a new file system, nor on a
link's name). -/
def reachesHost (binds : List Bind) (p : HostPath) : Bool :=
  match view binds p with
  | some b => b.mode.host
  | none => false

/-- Whether the mounts let an access through: a path that a mount shows, written only where the
mount is writable or new (`/tmp`, `/proc`, `/dev`). -/
def mountAllows (binds : List Bind) (a : Access) : Bool :=
  match view binds a.path with
  | some b => !a.write || b.mode == .writable || b.mode == .fresh || b.mode == .proc || b.mode == .dev
  | none => false

/-- Whether a right lets a process read a file (`write` false) or write one (`write` true): a
right to list lets it do neither. -/
def Right.allows : Right → Bool → Bool
  | .write, _ => true
  | .read, w => !w
  | .list, _ => false

/-- Whether one Landlock layer lets an access of a file through: one of its rules does, beneath
its path. -/
def layerAllows (rules : List Rule) (a : Access) : Bool :=
  rules.any fun r => r.path.isPrefixOf a.path && r.right.allows a.write

/-- Whether one Landlock layer lets a process list a directory: a rule beneath whose path it is,
of any right. -/
def layerLists (rules : List Rule) (p : HostPath) : Bool :=
  rules.any (·.path.isPrefixOf p)

/-- What the kernel holds of a process of a launch: the mounts it sees, its Landlock layers
(each restricts it further), the names its connections are judged by, and whether its PID
namespace is its launch's own. -/
structure Restriction where
  binds : List Bind
  layers : List (List Rule)
  names : List String
  pid : Bool

/-- Whether a process may make an access: its mounts and each of its layers let it through. -/
def Restriction.allows (r : Restriction) (a : Access) : Bool :=
  mountAllows r.binds a && r.layers.all (layerAllows · a)

/-- The restriction of a launch's first process, bubblewrap having made the mounts `made`. -/
def Plan.root (pl : Plan) (made : List Bind) : Restriction where
  binds := made
  layers := [pl.rules]
  names := pl.names
  pid := pl.namespaces.contains .pid

/-- Whether a plan lets a process make an access, as made. -/
def Plan.allows (pl : Plan) (a : Access) : Bool :=
  (pl.root pl.binds).allows a

/-- The restrictions a process of a launch can have: its first process's, and a child's, which
is its parent's with any layers added. -/
inductive Descends (root : Restriction) : Restriction → Prop
  | refl : Descends root root
  | child {r : Restriction} (more : List (List Rule)) : Descends root r → Descends root { r with layers := r.layers ++ more }

/-! ## The egress -/

/-- An address the egress resolves a name to: four octets, or eight groups of sixteen bits. -/
inductive Address where
  | v4 (octets : List Nat)
  | v6 (groups : List Nat)
  deriving DecidableEq, Repr

/-- A number written in parts of `width` values each, the first part the highest: the value of
an IPv4 address's octets (`width` 256) or an IPv6 address's groups (`width` 0x10000); `none`
when there are not `count` parts or one is out of range. -/
def partsValue (width count : Nat) (parts : List Nat) : Option Nat :=
  if parts.length == count && parts.all (· < width) then some (parts.foldl (fun acc x => acc * width + x) 0)
  else none

/-- Whether a value of `bits` bits is in a network, given by an address's parts and the length of
its prefix. -/
def inNetwork (width count bits : Nat) (value : Nat) (net : List Nat × Nat) : Bool :=
  match partsValue width count net.1 with
  | some start => value / 2 ^ (bits - net.2) == start / 2 ^ (bits - net.2)
  | none => false

/-- The IPv4 networks that are not global: this network, the private ones, the shared one
(`100.64.0.0/10`, a carrier's and some clouds' metadata), loopback, link-local (the clouds'
metadata among them), the protocol assignments, the documentation ones, the old 6to4 relay,
the benchmarks', multicast, and the reserved ones with the broadcast address. -/
def v4NotGlobal : List (List Nat × Nat) :=
  [([0, 0, 0, 0], 8), ([10, 0, 0, 0], 8), ([100, 64, 0, 0], 10), ([127, 0, 0, 0], 8), ([169, 254, 0, 0], 16),
   ([172, 16, 0, 0], 12), ([192, 0, 0, 0], 24), ([192, 0, 2, 0], 24), ([192, 88, 99, 0], 24),
   ([192, 168, 0, 0], 16), ([198, 18, 0, 0], 15), ([198, 51, 100, 0], 24), ([203, 0, 113, 0], 24),
   ([224, 0, 0, 0], 4), ([240, 0, 0, 0], 4)]

/-- The IPv6 networks under the global unicast one (`2000::/3`) that are not global: the IETF's
protocol assignments (Teredo among them), the documentation ones, and 6to4. -/
def v6NotGlobal : List (List Nat × Nat) :=
  [([0x2001, 0, 0, 0, 0, 0, 0, 0], 23), ([0x2001, 0xdb8, 0, 0, 0, 0, 0, 0], 32), ([0x2002, 0, 0, 0, 0, 0, 0, 0], 16),
   ([0x3fff, 0, 0, 0, 0, 0, 0, 0], 20)]

/-- Whether four octets are a global IPv4 address: an address, in no network of `v4NotGlobal`. -/
def v4Global (octets : List Nat) : Bool :=
  match partsValue 256 4 octets with
  | some v => !v4NotGlobal.any (inNetwork 256 4 32 v)
  | none => false

/-- Whether eight groups are a global IPv6 address: an address under `2000::/3`, in no network of
`v6NotGlobal`. Every other one is not: loopback, unspecified, unique-local (`fc00::/7`, AWS's
metadata among them), link-local, multicast, and the reserved ones, the IPv4-compatible and
the local NAT64 (`64:ff9b:1::/48`) among them. -/
def v6Global (groups : List Nat) : Bool :=
  match partsValue 0x10000 8 groups with
  | some v => inNetwork 0x10000 8 128 v ([0x2000, 0, 0, 0, 0, 0, 0, 0], 3) && !v6NotGlobal.any (inNetwork 0x10000 8 128 v)
  | none => false

/-- The IPv4 address that an IPv6 address carries and stands for: an IPv4-mapped one
(`::ffff:0:0/96`) and one of NAT64's well-known prefix (`64:ff9b::/96`). -/
def Address.embedded : Address → Option (List Nat)
  | .v6 [0, 0, 0, 0, 0, 0xffff, h, l] => some [h / 256, h % 256, l / 256, l % 256]
  | .v6 [0x64, 0xff9b, 0, 0, 0, 0, h, l] => some [h / 256, h % 256, l / 256, l % 256]
  | _ => none

/-- Whether the egress refuses an address whatever its name (`refused_address`): one of the
worker host's own (`own`), one that is not global, or one that carries an IPv4 address
(`Address.embedded`) that is one of `own` or not global; and no address. -/
def refusedAddress (own : List Address) (a : Address) : Bool :=
  own.contains a ||
    match a.embedded, a with
    | some v, _ => own.contains (.v4 v) || !v4Global v
    | none, .v4 o => !v4Global o
    | none, .v6 g => !v6Global g

/-- Whether a name of the egress's list covers a name asked for: `*` covers every name, `*.x`
every name under `x`, and any other the name itself. -/
def nameMatches (pattern name : String) : Bool :=
  pattern == "*" || pattern == name ||
    match pattern.toList with
    | '*' :: '.' :: rest => ('.' :: rest).isSuffixOf name.toList
    | _ => false

/-- An entry of the egress's list, split into the name it covers and the port it names:
`name:port`, the port in decimal digits, names one; any other entry is a name alone. -/
def splitEntry (entry : String) : String × Option Nat :=
  match entry.splitOn ":" with
  | [name, port] =>
    if !port.isEmpty && port.toList.all Char.isDigit then
      (name, some (port.toList.foldl (fun acc c => acc * 10 + (c.toNat - '0'.toNat)) 0))
    else (entry, none)
  | _ => (entry, none)

/-- A request to the egress: `CONNECT name:port`, an HTTP request with an absolute URI, or
anything else. -/
inductive EgressAsk where
  | connect (name : String) (port : Nat)
  | http (name : String) (port : Nat)
  | other
  deriving DecidableEq, Repr

/-- The name a request asks for. -/
def EgressAsk.name? : EgressAsk → Option String
  | .connect name _ => some name
  | .http name _ => some name
  | .other => none

/-- The port an entry of the egress's list allows for a request when it names none: 443 for
`CONNECT` (HTTPS), 80 for plain HTTP. -/
def EgressAsk.usualPort : EgressAsk → Nat
  | .connect _ _ => 443
  | .http _ _ => 80
  | .other => 0

/-- The port a request asks for. -/
def EgressAsk.port : EgressAsk → Nat
  | .connect _ port => port
  | .http _ port => port
  | .other => 0

/-- Whether an entry of the egress's list lets a request for `name` through: the entry's name
covers it, and the request asks for the port the entry names, or, when it names none, for the
usual port of the request (`EgressAsk.usualPort`). -/
def entryAllows (entry : String) (ask : EgressAsk) (name : String) : Bool :=
  let (pattern, port) := splitEntry entry
  nameMatches pattern name && ask.port == port.getD ask.usualPort

/-- Why the egress refused a request (`403`): not a request it takes, a name not listed at the
port asked for, a name that resolves to nothing, or one with an address it refuses. -/
inductive EgressRefusal where
  | method
  | name
  | unresolved
  | address
  deriving DecidableEq, Repr

/-- What the egress answers: it connects to the addresses, or refuses. -/
inductive EgressAnswer where
  | pass (addresses : List Address)
  | refused (why : EgressRefusal)
  deriving DecidableEq, Repr

/-- `Egress.decide(ask)`: a request for a name and port an entry of the list allows
(`entryAllows`), whose name resolves to addresses none of which it refuses, is passed to those
addresses; any other is refused. The egress resolves the name itself (`resolve`): inside, no
name can be resolved. -/
def egress (names : List String) (own : List Address) (resolve : String → List Address) (ask : EgressAsk) :
    EgressAnswer :=
  match ask.name? with
  | none => .refused .method
  | some name =>
    if !names.any (entryAllows · ask name) then .refused .name
    else if (resolve name).isEmpty then .refused .unresolved
    else if (resolve name).any (refusedAddress own) then .refused .address
    else .pass (resolve name)

/-! ## The canary and a worker's hello -/

/-- One item the canary checks, the mechanism that answers it, and the outcomes it passes with
(`ok` for one that must work). -/
structure Probe where
  item : Nat
  mechanism : Mechanism
  expected : List String
  deriving DecidableEq, Repr

/-- The canary's items: a write, a rename and a `stat` that the mounts refuse, a writable
directory, a write only Landlock refuses, the egress's listed and unlisted names, a direct
connection and an abstract socket that the network namespace refuses, a signal to the worker
that the PID namespace refuses, a user namespace that cannot be made, `no_new_privs` and the
filter, a refused system call, the descriptors and variables, seen from outside the end of
every process at the kill and the read-only files unchanged, and a directory that can be listed
naming only what is shown in it, in which Landlock lets no file be read. -/
def probes : List Probe :=
  [⟨1, .mount, ["EROFS"]⟩, ⟨2, .mount, ["EBUSY"]⟩, ⟨3, .mount, ["ENOENT"]⟩, ⟨4, .mount, ["ok"]⟩,
    ⟨5, .landlock, ["EACCES"]⟩, ⟨6, .egress, ["ok"]⟩, ⟨7, .egress, ["403"]⟩, ⟨8, .network, ["ENETUNREACH"]⟩,
    ⟨9, .network, ["ECONNREFUSED"]⟩, ⟨10, .pid, ["ESRCH"]⟩, ⟨11, .userns, ["ENOSPC"]⟩,
    ⟨12, .seccomp, ["ok"]⟩, ⟨13, .seccomp, ["EPERM"]⟩, ⟨14, .session, ["ok"]⟩, ⟨15, .pid, ["ok"]⟩,
    ⟨16, .mount, ["ok"]⟩, ⟨17, .mount, ["ok"]⟩, ⟨18, .landlock, ["EACCES"]⟩]

/-- Whether an item passed: the canary reported an outcome for it, one of those it passes with.
An item with no outcome (the canary timed out, ended or wrote what cannot be read) and an
outcome not expected (an errno not known) fail. -/
def Probe.passes (seen : List (Nat × String)) (pr : Probe) : Bool :=
  match seen.lookup pr.item with
  | some outcome => pr.expected.contains outcome
  | none => false

/-- What the worker found of bubblewrap on its `PATH`. -/
inductive Bwrap where
  | missing
  | setuid
  | found
  deriving DecidableEq, Repr

/-- What a worker's hello says of its confinement: its operating system, bubblewrap, whether it
runs as root (its effective user is 0, `root`), and each item's outcome in the canary. -/
structure Hello where
  os : String
  bwrap : Bwrap
  root : Bool
  canary : List (Nat × String)
  deriving DecidableEq, Repr

/-- Why a worker does not confine. -/
inductive Unconfining where
  | notLinux (os : String)
  | noBwrap (seen : Bwrap)
  | root
  | canaryFailed (item : Nat)
  deriving DecidableEq, Repr

/-- Why the worker does not confine: an operating system other than Linux, bubblewrap missing
or setuid, a worker that runs as root (a launch's user would be root on the worker's host, and
read what only root may), or the first item of the canary that failed; `none` when it
confines. -/
def Hello.why (h : Hello) : Option Unconfining :=
  if h.os != "linux" then some (.notLinux h.os)
  else if h.bwrap != .found then some (.noBwrap h.bwrap)
  else if h.root then some .root
  else (probes.find? (fun pr => !pr.passes h.canary)).map (fun pr => .canaryFailed pr.item)

/-- Whether a worker confines launches. -/
def Hello.confines (h : Hello) : Bool :=
  h.why.isNone

/-- The mechanisms the worker measured: on Linux with bubblewrap, each one whose items all
passed. -/
def Hello.features (h : Hello) : List Mechanism :=
  if h.os == "linux" && h.bwrap == .found then
    Mechanism.all.filter fun m => probes.all fun pr => pr.mechanism != m || pr.passes h.canary
  else []

/-- A name the egress of the canary answers itself, connecting nowhere. -/
def canaryName : String := "canary.contraagent.invalid"

/-- The canary's input: the worker's own paths, with one writable directory, a read-only file
in it, and the canary's name; and, besides its kind's paths, in a directory of its own (`tree`)
a path its `read` shows (`shown`) but for one it hides (`left`), which the worker shows as the
two other entries of `shown` (`a`, `b`), and can list (`shown` and `tree`). -/
def ConfineInput.canary (i : ConfineInput) (tree : HostPath) : ConfineInput :=
  { i with write := [["w"]], outputs := [], readOnly := [["w", "r"]], network := [canaryName],
           hide := i.hide ++ [tree ++ ["shown", "left"]],
           kindRead := i.kindRead ++ [tree ++ ["shown", "a"], tree ++ ["shown", "b"]],
           listable := i.listable ++ [tree ++ ["shown"], tree] }

/-- The canary's plan: its input's, with one more directory writable by the mounts that no
Landlock rule lets it write (item 5), and one more file shown read-only by the mounts in a
directory that can be listed, which no Landlock rule lets it read (item 18). -/
def Plan.probe (pl : Plan) (dir file : HostPath) : Plan :=
  { pl with binds := pl.binds ++ [⟨dir, .writable⟩, ⟨file, .readOnly⟩] }

/-- A kind of rule a plan uses. -/
inductive RuleKind where
  | hidden
  | readOnly
  | writable
  | rebind
  | fresh
  | landlock
  | seccomp
  | egress
  | listable
  deriving DecidableEq, Repr

/-- The kinds of rule a plan uses: what it hides (always: the root is empty), a read-only
mount, a writable one, a read-only mount under a writable one, a new file system, Landlock,
seccomp, the directory of the launch's sockets, and a directory that can be listed. -/
def Plan.kinds (pl : Plan) : List RuleKind :=
  [RuleKind.hidden] ++
    (if pl.binds.any (·.mode.readOnlyMount) then [RuleKind.readOnly] else []) ++
    (if pl.binds.any (·.mode == .writable) then [RuleKind.writable] else []) ++
    (if pl.binds.any (fun b => b.mode == .readOnly &&
        pl.binds.any (fun w => w.mode == .writable && w.path.isPrefixOf b.path)) then [RuleKind.rebind] else []) ++
    (if pl.binds.any (·.mode == .fresh) then [RuleKind.fresh] else []) ++
    (if pl.rules.isEmpty then [] else [RuleKind.landlock]) ++
    (if pl.seccomp.isEmpty then [] else [RuleKind.seccomp]) ++
    (if pl.binds.any (·.mode == .egress) then [RuleKind.egress] else []) ++
    (if pl.rules.any (·.right == .list) then [RuleKind.listable] else [])

/-- The items of the canary that check a kind of rule. -/
def RuleKind.items : RuleKind → List Nat
  | .hidden => [3]
  | .readOnly => [1, 16]
  | .writable => [4]
  | .rebind => [2]
  | .fresh => [4]
  | .landlock => [5]
  | .seccomp => [12, 13]
  | .egress => [6, 7]
  | .listable => [17, 18]

/-! ## What starts a confined launch -/

/-- Why a worker refuses a confined launch (`ended` with `launch_failed`, not retried): it does
not confine, or it cannot make the launch's plan. -/
inductive Refusal where
  | unverified (why : Unconfining)
  | plan (error : ConfineError)
  deriving DecidableEq, Repr

/-- `prepare(hello, input)` of the worker: the plan of a confined launch, only when the
worker's canary passed and the plan can be made with the mechanisms it measured. -/
def prepare (hello : Hello) (i : ConfineInput) : Except Refusal Plan :=
  match hello.why with
  | some why => .error (.unverified why)
  | none =>
    match compile hello.features i with
    | .ok pl => .ok pl
    | .error e => .error (.plan e)

/-- Whether the run sends a launch on a connection whose worker said `hello`: a confined launch
only to a worker that confines. -/
def admits (hello : Hello) (confined : Bool) : Bool :=
  !confined || hello.confines

/-- `through_no_link(offered, written, real)`: a path of the worker's host that a kind's
confinement shows or leaves out, as the confinement writes it (`written`) and as the worker's
host resolves it (`real`), when it passes through no symbolic link below a path the worker
offers: some path of the worker's `read` or `offer` (`offered`: each as written and as resolved)
holds it as written, it names no `..`, and for each that holds it, the resolved path is that
path resolved, followed by the rest of it as written. The resolved path then; `none` else. -/
def throughNoLink (offered : List (HostPath × HostPath)) (written real : HostPath) : Option HostPath :=
  let holding := offered.filter (·.1.isPrefixOf written)
  if !written.contains ".." && !holding.isEmpty && holding.all (fun o => o.2 ++ written.drop o.1.length == real) then
    some real
  else none

/-! ## What the run sends a worker -/

/-- A path's segments, without the empty ones and `.`. -/
def relSegments (path : String) : List String :=
  (path.splitOn "/").filter fun s => s != "" && s != "."

/-- Whether a path of the working directory is a directory's or under it. -/
def underDir (dir path : String) : Bool :=
  (relSegments dir).isPrefixOf (relSegments path)

/-- `sends(path)`: whether the run sends a worker a file of the working directory for a launch
of a confined kind: never one in a git directory (`gitPath`), whose hooks and config would run
outside the confinement and whose config may hold a token; else one that a `read` pattern
matches (`readMatches`) or that is under a `write` directory, and that the worker's `exclude`
does not leave out. -/
def sends (readMatches excluded : String → Bool) (c : Confinement) (path : String) : Bool :=
  !gitPath path && (readMatches path || c.write.any (underDir · path)) && !excluded path

/-- The working directory as the run sends it: the files it sends, and no other. -/
def copyOf (readMatches excluded : String → Bool) (c : Confinement) (dir : Dir) : Dir :=
  fun path => if sends readMatches excluded c path then dir path else none

/-- A file the run would put in a confined launch's copy (`Shipped`): its place in the copy,
relative to the copy's root (`cwd/src/a.py`, `plugins/0/agents/a.md`), and its path on the run's
host with every link followed, from which the run reads it. -/
structure Shipped where
  copy : String
  source : String
  deriving DecidableEq, Repr

/-- What the run leaves out of every copy (`Leaves`): each path of `left` (the runs directory and
the config file the run was started with) and whatever lies under one, but the launch's own call
file (`call`) and what lies under its run's `out/` (`out`), the outputs of the run it may be
given as input files; `""` names none. -/
structure Leaves where
  left : List String
  call : String := ""
  out : String := ""
  deriving DecidableEq, Repr

/-- `left_out(under, same, leaves, source)`: whether the run leaves a file of its host out of
every copy: it is a path of `leaves.left` or lies under one, and it is neither the launch's own
call file nor under its run's `out/`. `same a b` says whether two paths name one file and
`under d p` whether `p` lies under the directory `d`, as the run's host answers by device and
inode. -/
def leftOut (under same : String → String → Bool) (l : Leaves) (source : String) : Bool :=
  !same source l.call && !under l.out source && l.left.any fun d => same source d || under d source

/-- `ships(file)`: whether the run puts a file in a confined launch's copy: never one whose place
in the copy or whose path on the run's host goes into a git directory (`gitPath`), whose hooks
and config would run outside the confinement and whose config may hold a token; nor one the run
leaves out of every copy (`left`, which the run decides by `leftOut`: of the runs directory and
the config file, only the launch's own call file and its run's outputs reach a copy). -/
def ships (left : String → Bool) (f : Shipped) : Bool :=
  !gitPath f.copy && !gitPath f.source && !left f.source

/-- `frame(...)`: the files of a confined launch's copy, as the run puts them in it, in order:
the files the launch needs (`needed`: the call file, its input and output files, the files of
its plugin directories, its settings and its context files), then the files of the working
directory that `sends` lets through (`tree`, each by its path relative to the working directory),
each only when `ships` lets it through. Every file of the copy passes `ships` here, and no file
reaches the copy another way. -/
def frame (readMatches excluded left : String → Bool) (c : Confinement) (tree : List (String × Shipped))
    (needed : List Shipped) : List Shipped :=
  (needed ++ (tree.filter fun t => sends readMatches excluded c t.1).map (·.2)).filter (ships left)

/-! ## The paths a worker shows, against the hidden ones by device and inode -/

/-- `refused_by_file(...)`: the first path a worker would show whole (`shown`) that names a hidden
path's file by the device and inode the worker observed (`file`): one that is a hidden path or
lies in one, by itself or a directory above it, but a hole's own hidden path, the directory just
above the hole; or one that is a directory above a hidden path. `none` when none does: the
worker then shows them. -/
def apartByFile (file : HostPath → Nat) (hide holes shown : List HostPath) : Option HostPath :=
  shown.find? fun s =>
    ((List.range (s.length + 1)).any fun n =>
        !(holes.contains s && n + 1 == s.length) && hide.any fun h => file (s.take n) == file h) ||
      hide.any fun h => (List.range h.length).any fun n => file s == file (h.take n)

/-! ## What `contraagent check` and the run's start refuse -/

/-- A kind as the check reads it: its confinement, its worker (`none`: this host), the routes
of its failover chain, its `changes` patterns, the paths of the worker's host its worker
lets a kind show (`offered`: the worker's `read` and `offer`), and the run's working directory
(`workdir`, `none` when the check is not told it), which a launch sees only through its copy:
the worker refuses a plan that shows a path of the host under it (`ConfineInput.hidden`). -/
structure KindSpec where
  name : String
  confinement : Option Confinement
  worker : Option String
  routes : List Route
  changes : List String
  offered : List String := []
  workdir : Option String := none
  deriving Repr

/-- What the check asks of a route: whether its coding agent can run it confined
(`Backend.confined` answers for it, with its route's names), and the types of the credential it
launches with (a pool's members' types). -/
structure RouteFacts where
  confinable : Route → Bool
  types : Route → List String

/-- The credential types a confined kind may launch with: a secret the worker passes, or a login of
the worker's (`subscription`, and `ambient`, the worker's own), of which the launch gets a copy
that the worker writes back only as `settleLogin` says. Any other (`workload_identity`, the
worker host's own identity) is refused. -/
def acceptedCredentials : List String :=
  ["api_key", "oauth_token", "gateway", "bedrock", "vertex", "subscription", "ambient"]

/-- A directory of the working directory, as the segments of a pattern that spells it. -/
def literalParts (dir : String) : List RawPart :=
  (relSegments (dir.replace "\\" "/")).map fun seg => .name (seg.toList.map .lit)

/-- Whether everything a pattern covers is under a directory: its first segments spell the
directory. -/
def withinDir (pattern dir : String) : Bool :=
  (literalParts dir).isPrefixOf (rawParts pattern)

/-- The characters a pattern's segment spells when it holds characters only. -/
def literalChars : List RawTok → Option (List Char)
  | [] => some []
  | .lit c :: rest => (literalChars rest).map (c :: ·)
  | _ :: _ => none

/-- Whether a pattern's segment is a git directory's name (`gitName`), spelled in characters
only. -/
def gitPart : RawPart → Bool
  | .name tokens => (literalChars tokens).any fun cs => gitName (String.ofList cs)
  | .globstar => false

/-- Whether a pattern may cover `.git` or a file under it, in any case, or names a git
directory's in a segment (`gitName`, the write-back's rule). -/
def coversGit (pattern : String) : Bool :=
  meet (parse pattern) (parse ".git") || (rawParts pattern).any gitPart

/-- Whether a kind's patterns leave a git directory out: `!` and a git directory's name
(`gitName`, the write-back's rule: `.git` in any case among them), alone or with `/**`. -/
def keepsGitOut (changes : List String) : Bool :=
  changes.any fun p =>
    match p.toList with
    | '!' :: rest =>
      match rawParts (String.ofList rest) with
      | [part] => gitPart part
      | [part, .globstar] => gitPart part
      | _ => false
    | _ => false

/-- Whether an entry of a confinement's `read` is a path of the worker's host it shows: it is
absolute. -/
def hostEntry (entry : String) : Bool :=
  entry.startsWith "/"

/-- A path of a confinement's declared parent, as its text gives it (`declared_parent`): its
segments before the first that names a field, a segment with `{` (`Template.parent` of the
template the text is, `{{` read as a field too). The check reads a path of the worker's host by
it: every path the call's values fill in lies under it. -/
def declaredParent (path : String) : String :=
  "/" ++ "/".intercalate ((relSegments path).takeWhile fun s => !s.contains '{')

/-- Whether a path of the working directory may be another or lie under it once the call's values
are filled in (`may_under`): their segments agree one by one, a segment that names a field (with
`{`) agreeing with any. -/
def mayUnder (dir path : String) : Bool :=
  let ds := relSegments dir
  let ps := relSegments path
  ds.length ≤ ps.length && (ds.zip ps).all fun dp => dp.1.contains '{' || dp.2.contains '{' || dp.1 == dp.2

/-- A pattern with each field read as `*`, as any name it may be filled in with (`as_glob`). -/
def asGlob (pattern : String) : String :=
  ((pattern.replace "{unit}" "*").replace "{key}" "*").replace "{kind}" "*"

/-- The paths of the worker's host a confinement shows: those of its `read`, and those its mounts
show. -/
def Confinement.hostPaths (c : Confinement) : List String :=
  c.read.filter hostEntry ++ c.mount.map (·.2)

/-- Whether a path of the worker's host is one of `offered` or under one; the check asks it of a
path's declared parent. -/
def offers (offered : List String) (path : String) : Bool :=
  offered.any fun o => (relSegments o).isPrefixOf (relSegments path)

/-- Whether a path of the worker's host, once the call's values fill it in, may be the run's
working directory `workdir` or lie under it (`mayUnder`); false when there is none. -/
def inWorkdir (workdir : Option String) (path : String) : Bool :=
  workdir.any fun w => mayUnder w path

/-- The `write` directory or the `changes` pattern of a kind that a mount's path covers or lies
under, once the call's values are filled in: a directory that may be the mount's path, under it
or above it (`mayUnder`), and a pattern that may cover the mount's path or a path under it, each
field read as any name (`asGlob`). -/
def mountOver (write changes : List String) (path : String) : List String :=
  write.filter (fun w => mayUnder w path || mayUnder path w) ++
    (covering changes).filter fun p => meet (parse (asGlob p)) (parse path) || meet (parse (asGlob p)) (parse (path ++ "/**"))

/-- What the check refuses. -/
inductive Problem where
  | here (kind : String)
  | unconfinable (kind : String) (route : String × String × String)
  | unaccepted (kind : String) (credential : String) (type : String)
  | outside (kind : String) (pattern : String)
  | git (kind : String) (pattern : String)
  | unoffered (kind : String) (path : String)
  | underWorkdir (kind : String) (path : String)
  | mountOver (kind : String) (mount : String) (over : String)
  | mountGit (kind : String) (mount : String)
  | mixed (worker : String) (kind : String)
  | unverified (worker : String) (why : Unconfining)
  deriving DecidableEq, Repr

/-- The problems of a kind under its confinement `c`: that it runs on this host, each route
that cannot run confined, each credential type not accepted, each `changes` pattern under no
`write` directory, unless `.git` is left out each pattern that may cover it, each path of the
worker's host it shows whose declared parent its worker does not offer, each one that may be the
run's working directory or lie under it once filled in, each mount over a path it writes or
changes, and each mount whose path names a git directory. -/
def KindSpec.problemsUnder (facts : RouteFacts) (k : KindSpec) (c : Confinement) : List Problem :=
  (if k.worker.isNone then [Problem.here k.name] else []) ++
    (k.routes.filter (!facts.confinable ·)).map (fun r => Problem.unconfinable k.name r.identity) ++
    k.routes.flatMap (fun r => ((facts.types r).filter (!acceptedCredentials.contains ·)).map
      (Problem.unaccepted k.name r.credential)) ++
    ((covering k.changes).filter (fun p => !c.write.any (withinDir p))).map (Problem.outside k.name) ++
    (if keepsGitOut k.changes then [] else ((covering k.changes).filter coversGit).map (Problem.git k.name)) ++
    (c.hostPaths.filter (fun p => !offers k.offered (declaredParent p))).map (Problem.unoffered k.name) ++
    (c.hostPaths.filter (inWorkdir k.workdir ·)).map (Problem.underWorkdir k.name) ++
    c.mount.flatMap (fun m => (mountOver c.write k.changes m.1).map (Problem.mountOver k.name m.1)) ++
    ((c.mount.map (·.1)).filter (fun m => (relSegments m).any gitName)).map (Problem.mountGit k.name)

/-- The problems of one kind: none without a confinement. -/
def KindSpec.problems (facts : RouteFacts) (k : KindSpec) : List Problem :=
  match k.confinement with
  | none => []
  | some c => k.problemsUnder facts c

/-- The worker of a kind without a confinement, when a kind with one names it too. -/
def KindSpec.sharedWorker (ks : List KindSpec) (t : KindSpec) : Option String :=
  match t.confinement, t.worker with
  | none, some w => if ks.any (fun s => s.worker == some w && s.confinement.isSome) then some w else none
  | _, _ => none

/-- A kind without a confinement on a worker that also runs a kind with one. -/
def mixedProblems (ks : List KindSpec) : List Problem :=
  ks.filterMap fun t => (t.sharedWorker ks).map (Problem.mixed · t.name)

/-- `contraagent check`'s refusals of confinement. -/
def checkProblems (facts : RouteFacts) (ks : List KindSpec) : List Problem :=
  ks.flatMap (KindSpec.problems facts) ++ mixedProblems ks

/-- The workers that a kind with a confinement names. -/
def confinedWorkers (ks : List KindSpec) : List String :=
  (ks.filterMap fun k => if k.confinement.isSome then k.worker else none).eraseDups

/-- The run's start: the check's refusals, and each worker a confined kind names that does not
confine, by its hello (`hello`). -/
def startProblems (facts : RouteFacts) (ks : List KindSpec) (hello : String → Hello) : List Problem :=
  checkProblems facts ks ++ (confinedWorkers ks).filterMap fun w => (hello w).why.map (Problem.unverified w)

/-! ## A launch's copy of its login

A launch on a login of the worker's (`subscription`, `ambient`) gets a copy of the login file in
its state directory, and its coding agent may refresh it there. After the launch, the worker
writes the copy back over its own login only when the copy changed into a login that names the
same account as the worker's and is newer; otherwise it keeps its own and records why. The
worker reads the copy through no link the launch left, and reads, decides and replaces its own
login under a lock, so `settleLogin` is one step. -/

/-- What a login file of a coding agent names, as its backend reads it (`Backend.read_login`): the
account it signs in as (none when the file names none) and when it was last refreshed or
expires, which a refresh makes later. -/
structure Login where
  account : Option String
  fresh : Int
  deriving DecidableEq, Repr

/-- A launch's copy of its login after the launch, as the worker reads it: not a regular file it
reads (`unfit`: missing, a link, a FIFO or a device, or longer than it takes), as the worker
placed it, changed into no login of the coding agent (`malformed`), or changed into a login. -/
inductive LoginCopy where
  | unfit
  | unchanged
  | malformed
  | login (login : Login)
  deriving DecidableEq, Repr

/-- What the worker does with a launch's copy of its login: writes it back (`written`), has
nothing to write (`unchanged`), or keeps its own login, because the copy is `unfit` or
`malformed`, its own is no longer a login (`source`), one of the two names no account
(`unnamed`), the copy names another account (`otherAccount`), or the copy is not newer
(`notNewer`). -/
inductive LoginOutcome where
  | written
  | unchanged
  | unfit
  | malformed
  | source
  | unnamed
  | otherAccount
  | notNewer
  deriving DecidableEq, Repr

/-- The decision on a launch's copy of its login (`login_write_back`), given the worker's own login
as it reads it now (`source`, none when it is not a login). -/
def loginWriteBack (source : Option Login) : LoginCopy → LoginOutcome
  | .unfit => .unfit
  | .unchanged => .unchanged
  | .malformed => .malformed
  | .login c =>
    match source with
    | none => .source
    | some s =>
      match s.account, c.account with
      | some a, some b => if a = b then (if s.fresh < c.fresh then .written else .notNewer) else .otherAccount
      | _, _ => .unnamed

/-- The copy as the worker finds it: its content (none when it is not a regular file the worker
reads), against the content the worker placed, read by `parse` (`Backend.read_login`). -/
def LoginCopy.of {α : Type} [DecidableEq α] (parse : α → Option Login) (placed : α) : Option α → LoginCopy
  | none => .unfit
  | some c => if c = placed then .unchanged else ((parse c).map .login).getD .malformed

/-- The write-back of a launch's copy of its login (`settle_login`): the worker's login after it
(none when it has none) and the outcome. `source` is the content of the worker's login, `placed`
the content of the copy it placed, and `copy` the content it reads back. -/
def settleLogin {α : Type} [DecidableEq α] (parse : α → Option Login) (placed : α) (source copy : Option α) :
    Option α × LoginOutcome :=
  match loginWriteBack (source.bind parse) (LoginCopy.of parse placed copy) with
  | .written => (copy, .written)
  | o => (source, o)

end Contraagent
