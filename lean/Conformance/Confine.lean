import Lean.Data.Json
import Contraagent.Remote.Confine
import Contraagent.Backends.Launch

/-!
# Scenarios of a kind's confinement

A scenario has a part for each decision: a launch's input and the mechanisms a worker measured
(`compile`, of the input and of its canary's), an egress's names, the worker host's own
addresses, what DNS answers and the requests it is asked (`egress`), hellos (`Hello.why`,
`Hello.features`), kinds with their routes, what each route can do and the hello of each worker
(`checkProblems`, `startProblems`), pairs of a pattern and a directory (`withinDir`), patterns
(`coversGit`), lists of patterns (`keepsGitOut`), the files of a working directory with what
a `read` pattern matches, what the worker leaves out and what the launch needs (`sends`,
`copyOf`), a launch's copies of its login, as logins (`loginWriteBack`) and as contents
(`settleLogin`), launches' inputs whose own paths are placed well and whose kind hides paths of
the host (`compile`), the paths a kind hides and the holes in them with a path (`hiddenAt`), mounts
with a directory (`listing`), the paths a worker offers with a path as written and as resolved
(`throughNoLink`), values (`fillable`), templates with the call's values (`fillPath`), paths
(`declaredParent`, `asGlob`) and pairs of them (`mayUnder`). `runScenario` plays it on the
specification and returns what each answers.
`tests/lean/confine_scenarios.py` plays the same scenario on `remote/confine.py`.
-/

namespace Conformance.Confine

open Lean (FromJson ToJson Json toJson)
open Contraagent

structure NeedsJ where
  install : List HostPath
  env : List (String × String)
  names : List String
  secrets : List HostPath
  deriving FromJson

structure InputJ where
  agent : String
  copy : HostPath
  write : List HostPath
  outputs : List HostPath
  readOnly : List HostPath
  state : HostPath
  socket : HostPath
  tmp : HostPath
  proc : HostPath
  dev : HostPath
  links : List (HostPath × HostPath)
  workdir : HostPath
  home : HostPath
  hidden : List HostPath
  system : List HostPath
  workerRead : List HostPath
  kindRead : List HostPath
  mounts : List (HostPath × HostPath)
  addOns : List HostPath
  hide : List HostPath
  holes : List HostPath
  listable : List HostPath
  needs : NeedsJ
  network : List String
  workerNetwork : List String
  credentialEnv : List (String × String)
  pipelineEnv : List (String × String)
  runEnv : List (String × String)
  port : Nat
  deriving FromJson

def InputJ.input (j : InputJ) : ConfineInput where
  agent := j.agent
  copy := j.copy
  write := j.write
  outputs := j.outputs
  readOnly := j.readOnly
  state := j.state
  socket := j.socket
  tmp := j.tmp
  proc := j.proc
  dev := j.dev
  links := j.links
  workdir := j.workdir
  home := j.home
  hidden := j.hidden
  system := j.system
  workerRead := j.workerRead
  kindRead := j.kindRead
  mounts := j.mounts
  addOns := j.addOns
  hide := j.hide
  holes := j.holes
  listable := j.listable
  needs := { install := j.needs.install, env := j.needs.env, names := j.needs.names, secrets := j.needs.secrets }
  network := j.network
  workerNetwork := j.workerNetwork
  credentialEnv := j.credentialEnv
  pipelineEnv := j.pipelineEnv
  runEnv := j.runEnv
  port := j.port

def mechanismName : Mechanism → String
  | .mount => "mount"
  | .landlock => "landlock"
  | .egress => "egress"
  | .network => "network"
  | .pid => "pid"
  | .userns => "userns"
  | .seccomp => "seccomp"
  | .session => "session"

def mechanismOf (name : String) : Option Mechanism :=
  Mechanism.all.find? (mechanismName · == name)

def modeName : Mode → String
  | .readOnly => "read_only"
  | .writable => "writable"
  | .fresh => "fresh"
  | .egress => "egress"
  | .proc => "proc"
  | .dev => "dev"
  | .link _ => "link"
  | .mounted _ => "mounted"

/-- A mount as `[path, mode]`, and a link's target or a mount's source after them. -/
def bindJson (b : Bind) : Json :=
  match b.mode with
  | .link t => Json.arr #[toJson b.path, Json.str (modeName b.mode), toJson t]
  | .mounted s => Json.arr #[toJson b.path, Json.str (modeName b.mode), toJson s]
  | m => Json.arr #[toJson b.path, Json.str (modeName m)]

def rightName : Right → String
  | .read => "read"
  | .write => "write"
  | .list => "list"

def namespaceName : Namespace → String
  | .user => "user"
  | .mount => "mount"
  | .pid => "pid"
  | .net => "net"
  | .ipc => "ipc"
  | .uts => "uts"

def ruleKindName : RuleKind → String
  | .hidden => "hidden"
  | .readOnly => "read_only"
  | .writable => "writable"
  | .rebind => "rebind"
  | .fresh => "fresh"
  | .landlock => "landlock"
  | .seccomp => "seccomp"
  | .egress => "egress"
  | .listable => "listable"

def bwrapName : Bwrap → String
  | .missing => "missing"
  | .setuid => "setuid"
  | .found => "found"

def bwrapOf : String → Bwrap
  | "found" => .found
  | "setuid" => .setuid
  | _ => .missing

def pairJson (p : String × String) : Json :=
  Json.arr #[Json.str p.1, Json.str p.2]

def planJson (pl : Plan) : Json :=
  Json.mkObj
    [("binds", Json.arr (pl.binds.map bindJson).toArray),
     ("rules", Json.arr (pl.rules.map fun r => Json.arr #[toJson r.path, Json.str (rightName r.right)]).toArray),
     ("seccomp", toJson pl.seccomp),
     ("names", toJson pl.names),
     ("env", Json.arr (pl.env.map pairJson).toArray),
     ("namespaces", toJson (pl.namespaces.map namespaceName)),
     ("fds", toJson pl.fds),
     ("cwd", toJson pl.cwd),
     ("kinds", toJson (pl.kinds.map ruleKindName))]

def refusedJson : ConfineError → Json
  | .missing ms => Json.mkObj [("missing", toJson (ms.map mechanismName))]
  | .misplaced a b => Json.mkObj [("misplaced", Json.arr #[toJson a, toJson b])]

def compiledJson : Except ConfineError Plan → Json
  | .ok pl => Json.mkObj [("plan", planJson pl)]
  | .error e => refusedJson e

/-- The canary's plan by what sets it apart from the launch's: its mounts, its names, the
directories its Landlock rules let a process list, and the kinds of rule it uses, and those of
its probe's. -/
def canaryJson (probeDir probeFile : HostPath) : Except ConfineError Plan → Json
  | .ok pl =>
    Json.mkObj
      [("binds", Json.arr (pl.binds.map bindJson).toArray),
       ("names", toJson pl.names),
       ("lists", toJson ((pl.rules.filter (·.right == .list)).map (·.path))),
       ("kinds", toJson (pl.kinds.map ruleKindName)),
       ("probeKinds", toJson ((pl.probe probeDir probeFile).kinds.map ruleKindName))]
  | .error e => refusedJson e

/-- An address as `{"v4": octets}` or `{"v6": groups}`. -/
def addressOf (j : Json) : Except String Address :=
  match j.getObjVal? "v4" with
  | .ok v => (FromJson.fromJson? v : Except String (List Nat)).map .v4
  | .error _ => do
    let v ← j.getObjVal? "v6"
    (FromJson.fromJson? v : Except String (List Nat)).map .v6

instance : FromJson Address := ⟨addressOf⟩

def addressJson : Address → Json
  | .v4 o => Json.mkObj [("v4", toJson o)]
  | .v6 g => Json.mkObj [("v6", toJson g)]

structure AskJ where
  kind : String
  name : String
  port : Nat
  deriving FromJson

def AskJ.ask (a : AskJ) : EgressAsk :=
  match a.kind with
  | "connect" => .connect a.name a.port
  | "http" => .http a.name a.port
  | _ => .other

def refusalName : EgressRefusal → String
  | .method => "method"
  | .name => "name"
  | .unresolved => "unresolved"
  | .address => "address"

def answerJson : EgressAnswer → Json
  | .pass addresses => Json.mkObj [("pass", Json.arr (addresses.map addressJson).toArray)]
  | .refused why => Json.mkObj [("refused", Json.str (refusalName why))]

structure EgressJ where
  names : List String
  own : List Address
  resolve : List (String × List Address)
  asks : List AskJ
  deriving FromJson

structure HelloJ where
  os : String
  bwrap : String
  root : Bool
  canary : List (Nat × String)
  deriving FromJson

def HelloJ.hello (h : HelloJ) : Hello :=
  { os := h.os, bwrap := bwrapOf h.bwrap, root := h.root, canary := h.canary }

def whyJson : Unconfining → Json
  | .notLinux os => Json.mkObj [("notLinux", Json.str os)]
  | .noBwrap seen => Json.mkObj [("noBwrap", Json.str (bwrapName seen))]
  | .root => Json.str "root"
  | .canaryFailed item => Json.mkObj [("canaryFailed", toJson item)]

def optionJson {α : Type} (f : α → Json) : Option α → Json
  | some a => f a
  | none => Json.null

structure ConfinementJ where
  read : List String
  write : List String
  network : List String
  mount : List (String × String)
  hide : List String
  deriving FromJson

def ConfinementJ.confinement (c : ConfinementJ) : Confinement :=
  { read := c.read, write := c.write, network := c.network, mount := c.mount, hide := c.hide }

structure RouteJ where
  agent : String
  model : String
  credential : String
  deriving FromJson

/-- What a route can do, by its identity: the first entry for it counts. -/
structure FactJ where
  agent : String
  model : String
  credential : String
  confinable : Bool
  types : List String
  deriving FromJson

structure KindJ where
  name : String
  confinement : Option ConfinementJ
  worker : Option String
  routes : List RouteJ
  changes : List String
  offered : List String
  workdir : Option String
  deriving FromJson

def KindJ.spec (k : KindJ) : KindSpec where
  name := k.name
  confinement := k.confinement.map (·.confinement)
  worker := k.worker
  routes := k.routes.map fun r => { agent := r.agent, model := r.model, credential := r.credential }
  changes := k.changes
  offered := k.offered
  workdir := k.workdir

def factsOf (fs : List FactJ) : RouteFacts :=
  let find := fun (r : Route) => fs.find? fun f => (f.agent, f.model, f.credential) == r.identity
  { confinable := fun r => (find r).any (·.confinable), types := fun r => ((find r).map (·.types)).getD [] }

def problemJson : Problem → Json
  | .here k => Json.mkObj [("here", Json.str k)]
  | .unconfinable k (a, m, c) => Json.mkObj [("unconfinable", Json.arr #[Json.str k, Json.arr #[Json.str a, Json.str m, Json.str c]])]
  | .unaccepted k c t => Json.mkObj [("unaccepted", Json.arr #[Json.str k, Json.str c, Json.str t])]
  | .outside k p => Json.mkObj [("outside", Json.arr #[Json.str k, Json.str p])]
  | .git k p => Json.mkObj [("git", Json.arr #[Json.str k, Json.str p])]
  | .unoffered k p => Json.mkObj [("unoffered", Json.arr #[Json.str k, Json.str p])]
  | .underWorkdir k p => Json.mkObj [("under_workdir", Json.arr #[Json.str k, Json.str p])]
  | .mountOver k m o => Json.mkObj [("mount_over", Json.arr #[Json.str k, Json.str m, Json.str o])]
  | .mountGit k m => Json.mkObj [("mount_git", Json.arr #[Json.str k, Json.str m])]
  | .mixed w k => Json.mkObj [("mixed", Json.arr #[Json.str w, Json.str k])]
  | .unverified w why => Json.mkObj [("unverified", Json.arr #[Json.str w, whyJson why])]

/-- A file the run would put in a launch's copy: its place in the copy and its path on the run's host. -/
structure ShippedJ where
  copy : String
  source : String
  deriving FromJson

/-- What the run leaves out of every copy: paths, the launch's own call file and its run's `out/`. -/
structure LeavesJ where
  left : List String
  call : String
  out : String
  deriving FromJson

structure SendsJ where
  read : List String
  excluded : List String
  confinement : ConfinementJ
  needed : List ShippedJ
  leaves : LeavesJ
  root : String
  paths : List String
  dir : List (String × String)
  deriving FromJson

structure LoginJ where
  account : Option String
  fresh : Int
  deriving FromJson

def LoginJ.login (l : LoginJ) : Login := { account := l.account, fresh := l.fresh }

/-- A launch's copy of its login: `kind` is `unfit`, `unchanged`, `malformed` or `login`, and
`login` is the login it names for the last. -/
structure CopyJ where
  kind : String
  login : Option LoginJ
  deriving FromJson

def CopyJ.copy (c : CopyJ) : LoginCopy :=
  match c.kind, c.login with
  | "unchanged", _ => .unchanged
  | "malformed", _ => .malformed
  | "login", some l => .login l.login
  | _, _ => .unfit

structure LoginCaseJ where
  source : Option LoginJ
  copy : CopyJ
  deriving FromJson

/-- A write-back over contents: what `parse` reads of each content (none: not a login), the
content the worker placed, its own login's and the copy's (none: missing, or not a regular file
it reads). -/
structure SettleJ where
  parse : List (String × Option LoginJ)
  placed : String
  source : Option String
  copy : Option String
  deriving FromJson

def outcomeName : LoginOutcome → String
  | .written => "written"
  | .unchanged => "unchanged"
  | .unfit => "unfit"
  | .malformed => "malformed"
  | .source => "source"
  | .unnamed => "unnamed"
  | .otherAccount => "other_account"
  | .notNewer => "not_newer"

def SettleJ.play (s : SettleJ) : Json :=
  let parse := fun (c : String) => ((s.parse.find? (·.1 == c)).bind (·.2)).map LoginJ.login
  let (after, outcome) := settleLogin parse s.placed s.source s.copy
  Json.arr #[optionJson Json.str after, Json.str (outcomeName outcome)]

/-- A piece of a template: `{"lit": text}` or `{"field": "unit" | "key" | "kind"}`. -/
def pieceOf (j : Json) : Except String Piece :=
  match j.getObjValAs? String "lit" with
  | .ok text => .ok (.lit text)
  | .error _ => do
    let f ← j.getObjValAs? String "field"
    match f with
    | "unit" => .ok (.field .unit)
    | "key" => .ok (.field .key)
    | "kind" => .ok (.field .kind)
    | other => .error s!"no field {other}"

instance : FromJson Piece := ⟨pieceOf⟩

/-- A template and the call's values of its fields. -/
structure FillJ where
  template : List (List Piece)
  unit : String
  key : String
  kind : String
  deriving FromJson

def FillJ.play (j : FillJ) : Json :=
  let v := fun (f : Field) => match f with
    | .unit => j.unit
    | .key => j.key
    | .kind => j.kind
  optionJson toJson (fillPath v j.template)

/-- The paths of the host a confinement's `read` shows, as templates, the paths it hides, and the
call's values. -/
structure HolesJ where
  read : List (List (List Piece))
  hide : List (List String)
  unit : String
  key : String
  kind : String
  deriving FromJson

/-- Of each template, whether it is a hole and whether it keeps clear of what is hidden, as a path
of `read` and as a mount's; and what `fillHoles` makes of them. -/
def HolesJ.play (j : HolesJ) : Json :=
  let v := fun (f : Field) => match f with
    | .unit => j.unit
    | .key => j.key
    | .kind => j.kind
  let paths := fun (ps : List (List String)) => Json.arr (ps.map toJson).toArray
  Json.mkObj
    [("holes", toJson (j.read.map fun t => j.hide.any (Template.holeOf · t))),
     ("clear", toJson (j.read.map fun t => [clearOfHide j.hide false t, clearOfHide j.hide true t])),
     ("split", optionJson (fun (r : List (List String) × List (List String)) => Json.arr #[paths r.1, paths r.2])
        (fillHoles v j.hide j.read))]

/-- The identities a worker observed of paths (any other is 0), the paths a kind hides, its holes,
and the paths it would show whole. -/
structure ApartJ where
  files : List (HostPath × Nat)
  hide : List HostPath
  holes : List HostPath
  shown : List HostPath
  deriving FromJson

def ApartJ.play (j : ApartJ) : Json :=
  let file := fun (p : HostPath) => ((j.files.find? (·.1 == p)).map (·.2)).getD 0
  optionJson toJson (apartByFile file j.hide j.holes j.shown)

/-- The paths a worker offers, each as written and as resolved, and a path as written and as
resolved. -/
structure ThroughJ where
  offered : List (HostPath × HostPath)
  written : HostPath
  real : HostPath
  deriving FromJson

/-- The paths a kind hides, the holes in them, and a path. -/
structure HiddenJ where
  hide : List HostPath
  holes : List HostPath
  path : HostPath
  deriving FromJson

structure Scenario where
  tree : HostPath
  features : List String
  input : InputJ
  assembled : List InputJ
  egress : EgressJ
  hellos : List HelloJ
  kinds : List KindJ
  facts : List FactJ
  workers : List (String × HelloJ)
  within : List (String × String)
  coversGit : List String
  keepsGitOut : List (List String)
  sends : SendsJ
  logins : List LoginCaseJ
  settles : List SettleJ
  hidden : List HiddenJ
  listings : List (List HostPath × HostPath)
  through : List ThroughJ
  fillable : List String
  fills : List FillJ
  holes : List HolesJ
  apart : List ApartJ
  parents : List String
  mayUnder : List (String × String)
  globs : List String
  deriving FromJson

/-- The hello of a worker the scenario gives none: one that confines. -/
def defaultHello : Hello := { os := "linux", bwrap := .found, root := false, canary := probes.map fun pr => (pr.item, pr.expected.headD "ok") }

/-- Play a scenario from its JSON. -/
def runScenario (text : String) : Json :=
  match Json.parse text >>= fun json => (FromJson.fromJson? json : Except String Scenario) with
  | .error message => Json.mkObj [("error", message)]
  | .ok sc =>
    let features := sc.features.filterMap mechanismOf
    let i := sc.input.input
    let resolve := fun (name : String) => ((sc.egress.resolve.find? (·.1 == name)).map (·.2)).getD []
    let answers := sc.egress.asks.map fun a => answerJson (egress sc.egress.names sc.egress.own resolve a.ask)
    let hellos := sc.hellos.map fun h =>
      Json.mkObj [("why", optionJson whyJson h.hello.why), ("features", toJson (h.hello.features.map mechanismName))]
    let facts := factsOf sc.facts
    let ks := sc.kinds.map (·.spec)
    let hello := fun (w : String) => ((sc.workers.find? (·.1 == w)).map (·.2.hello)).getD defaultHello
    let s := sc.sends
    let readMatches := fun (p : String) => s.read.contains p
    let excluded := fun (p : String) => s.excluded.contains p
    let c := s.confinement.confinement
    let dir : Dir := fun p => (s.dir.find? (·.1 == p)).map (·.2)
    let copy := copyOf readMatches excluded c dir
    let tree := s.paths.map fun p => (p, ({ copy := "cwd/" ++ p, source := s.root ++ p } : Shipped))
    let needed := s.needed.map fun n => ({ copy := n.copy, source := n.source } : Shipped)
    let leaves : Leaves := { left := s.leaves.left, call := s.leaves.call, out := s.leaves.out }
    let under := fun (d p : String) => d != "" && p.startsWith (d ++ "/")
    let same := fun (a b : String) => a != "" && a == b
    Json.mkObj
      [("compile", compiledJson (compile features i)),
       ("canary", canaryJson (i.home ++ ["probe"]) (sc.tree ++ ["p"]) (compile features (i.canary sc.tree))),
       ("egress", Json.arr answers.toArray),
       ("hellos", Json.arr hellos.toArray),
       ("check", Json.arr ((checkProblems facts ks).map problemJson).toArray),
       ("start", Json.arr ((startProblems facts ks hello).map problemJson).toArray),
       ("within", toJson (sc.within.map fun (p, d) => withinDir p d)),
       ("coversGit", toJson (sc.coversGit.map coversGit)),
       ("keepsGitOut", toJson (sc.keepsGitOut.map keepsGitOut)),
       ("sends", toJson (s.paths.map (sends readMatches excluded c))),
       ("frame", Json.arr ((frame readMatches excluded (leftOut under same leaves) c tree needed).map fun f =>
          Json.arr #[Json.str f.copy, Json.str f.source]).toArray),
       ("copy", Json.arr (s.paths.map fun p => Json.arr #[Json.str p, optionJson Json.str (copy p)]).toArray),
       ("logins", Json.arr (sc.logins.map fun l =>
          Json.str (outcomeName (loginWriteBack (l.source.map LoginJ.login) l.copy.copy))).toArray),
       ("settles", Json.arr (sc.settles.map SettleJ.play).toArray),
       ("assembled", Json.arr (sc.assembled.map fun j => compiledJson (compile features j.input)).toArray),
       ("hidden", toJson (sc.hidden.map fun h => hiddenAt h.hide h.holes h.path)),
       ("listings", toJson (sc.listings.map fun (ps, p) => listing (ps.map fun q => ⟨q, .readOnly⟩) p)),
       ("through", Json.arr (sc.through.map fun t => optionJson toJson (throughNoLink t.offered t.written t.real)).toArray),
       ("fillable", toJson (sc.fillable.map fillable)),
       ("fills", Json.arr (sc.fills.map FillJ.play).toArray),
       ("holes", Json.arr (sc.holes.map HolesJ.play).toArray),
       ("apart", Json.arr (sc.apart.map ApartJ.play).toArray),
       ("parents", toJson (sc.parents.map declaredParent)),
       ("mayUnder", toJson (sc.mayUnder.map fun (a, b) => mayUnder a b)),
       ("globs", toJson (sc.globs.map asGlob))]

end Conformance.Confine
