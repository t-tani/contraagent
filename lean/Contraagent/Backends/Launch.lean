import Contraagent.Dispatch.Task
import Contraagent.Runs.Spend

/-!
# The stops of a launch, the spend cap of a task, the run spend cap, and a confinement's paths

What `Stop` of `src/contraagent/_internal/backends/launch.py` names: why one launch of a
coding agent ended. The result of a task holds one of these, or one of a task's own
(`Stop.named`): `partial`, `skipped`, `deferred`, `cancelled` or `duplicate_key`.

What `Spend` of the same module decides: whether a task may launch again, with the
cost cap of that launch, given its kind's `max_spend_usd` and what its launches spent so
far. Every launch of the task asks it first: the first round of each hop, each correction
or continuation round, and the first hop of each fresh attempt.

What `RunSpend` of the same module decides: the run spend cap (`max_run_spend_usd`), the most
every launch of the run may cost together, across the invocations of the run. It holds what
the run's launches spent and the reservations of the launches that run now, one for each task
at most, for a task launches one round at a time. At the points where a round asks `Spend`, it
reserves what its launch may cost (`reserve`): the launch's cost cap under the task's spend cap
(`Spend.limit`), or, when that does not fit and no other launch holds a reservation, all that
is free. A launch that finds no room while others hold reservations waits for one of them to
settle, and a launch that finds nothing free and no reservation held finds the run spent out.
The launch runs under the smallest of its own cost cap, what the task may still spend and the
grant (`Spend.limitUnder`). After the launch, its reservation is settled with what the launch
reported it cost (`settle`).

A launch round reports what it cost, or reports no cost (`none`): a launch killed before its
coding agent reported, a coding agent that raised, or one that reported a cost of 0 for tokens it
used. Its cost is then not known, and it is not 0. A round whose launch started no process (the
run is stopping, its task was cancelled, or its command could not start: `process.NotStarted`)
ran nothing, and reports a cost of 0. A settle takes what the round reported: a cost
is charged as it is, and a round whose cost is not known is charged the most it could cost but
for one API call or one subagent it waited for, the cost cap it ran under: the run its reservation (`RunSpend.charge`), 0 when it
held none, and the task the same where the task's spend cap gave the cost cap
(`Spend.settle`). What a launch reports it cost holds what its coding agent's subagents cost: the
launch's own cost and each subagent's, not known when any of them is not (`withChildren`).

A cost here is money: what the launch's credential is charged (`charged`). Whether a credential
is charged for each call is what its table declares (`billing`), or, when it declares nothing, what
its coding agent's backend says of it for the launch's model (`Backend.metered`, an argument here):
`isMetered`. On a metered credential (an API key, a gateway, a cloud
account) a round reports what its coding agent reports, or no cost. A round on a flat-rate login
(a subscription) is charged nothing for a call, so it reports a cost of 0 whatever its coding agent
reports (`LaunchResult.as_flat_rate`); the agent's amount is its list-price estimate, which is no
cost and which this description does not hold. Such a round reserves 0 of the run spend cap and
runs under no cost cap (`Spend.reserve`, `Spend.costCap`).

What `fill_path` of the same module decides: a path of a kind's confinement (`Confinement`) is a
template, text with fields, and a launch of the task sees it with the call's values filled in. A
field is exactly `{unit}`, `{key}` or `{kind}`, with no format spec and no conversion (the config
and `fill_path` refuse `{unit:.2}` and `{unit!r}`), so a field stands for its value alone; a
template is then its segments, each its text and its fields in order (`Template`). A value fills a
field only when it is `fillable`: a name of one segment, not empty, not dots alone (`.`, `..`),
with no `/`, `\` or control character (C0, DEL or C1). A template's declared parent is its
segments before the first that names a field (`Template.parent`): every path a value fills in
lies under it, one name of the value's own below it (`Backends/Launch/Fill.lean`).

Left out: everything else of a launch (its command, its other limits and its transcript),
how the code reads a template's text into its pieces (`string.Formatter`: `{{` and `}}` are a
brace of the text) and escapes a value in a pattern of the working directory (`glob.escape`),
how a launch's cost is read from its coding agent's output and which costs are not known (which
metered routes are refused before anything launches is `Routing/Plan.lean`), how a backend tells
a metered credential from a flat-rate login (only that a declaration wins over it is here), the
billing that a settle records beside its charge, which nothing decides by, the threads that share a
`RunSpend` (each call is one step), and how long a waiting launch waits.
-/

namespace Contraagent

/-- The stops a launch ends with (the members of `Stop` in `launch.py`), in its order. -/
def launchStops : List Stop :=
  ["completed", "timeout", "max_turns", "budget", "context_budget", "stalled", "auth_failed", "api_error",
    "rate_limited", "refused", "aborted", "denied", "error", "no_output", "launch_failed", "invalid_output",
    "invalid_input", "credential_mismatch"]

/-- The spend cap of one task (`Spend`): the most its launches may spend together
(`max_spend_usd`, `none` for no cap), and what they spent so far. -/
structure Spend where
  cap : Option Cost := none
  spent : Cost := 0
  deriving DecidableEq, Repr

namespace Spend

/-- What the task may still spend (`Spend.remaining`); `none` with no cap. -/
def remaining (s : Spend) : Option Cost :=
  s.cap.map (· - s.spent)

/-- Whether the task may launch again (`Spend.admits`): with no cap always, else while its
launches spent less than the cap. -/
def admits (s : Spend) : Bool :=
  match s.remaining with
  | none => true
  | some left => decide (0 < left)

/-- The cost cap of the next launch (`Spend.limits`): the launch's own (`max_budget_usd`),
lowered to what the task may still spend. -/
def limit (s : Spend) (own : Option Cost) : Option Cost :=
  match own, s.remaining with
  | none, left => left
  | some cap, none => some cap
  | some cap, some left => some (min cap left)

/-- The spend after a launch that was charged `cost` (`Spend.charge`). -/
def charge (s : Spend) (cost : Cost) : Spend :=
  { s with spent := s.spent + cost }

/-- The spend after a launch round that reported `reported` and ran under the cost cap `cap`
(`Spend.settle`): charged what the round reported, or, when its cost is not known, its cost cap,
0 when it had none. What a round reports is the money its credential was charged (`charged`). -/
def settle (s : Spend) (reported : Option Cost) (cap : Option Cost) : Spend :=
  s.charge (reported.getD (cap.getD 0))

/-- The cost cap of the next launch under a grant of the run spend cap (`Spend.limits`, given
the grant): the smallest of the launch's own, what the task may still spend (`limit`) and the
grant, `none` for a run with no cap. -/
def limitUnder (s : Spend) (own : Option Cost) (grant : Option Cost) : Option Cost :=
  match s.limit own, grant with
  | none, grant => grant
  | some cap, none => some cap
  | some cap, some granted => some (min cap granted)

end Spend

/-- The cause of a deferral when the run spent its run spend cap (`run_spend`). -/
def runSpendCause : DeferralCause :=
  { cause := "run_spend" }

/-- What a reservation under the run spend cap answers (`RunGrant`). `granted`: the launch may
start, and may cost `amount` (`none` for a run with no cap). `waits`: the launch does not fit
while other launches hold reservations, and waits for one of them to settle. `spentOut`: the
run spent its cap, and no launch holds a reservation. -/
inductive RunGrant where
  | granted (amount : Option Cost)
  | waits
  | spentOut
  deriving DecidableEq, Repr

/-- The run spend cap (`RunSpend`): the most every launch of the run may cost together
(`max_run_spend_usd`, `none` for no cap), what the run's launches spent, and the reservation
each running launch holds, by the key of its task. -/
structure RunSpend where
  cap : Option Cost := none
  spent : Cost := 0
  held : List (Key × Cost) := []
  deriving DecidableEq, Repr

namespace RunSpend

/-- What the reservations held add up to. -/
def reserved (r : RunSpend) : Cost :=
  (r.held.map (·.2)).sum

/-- What is free under the cap (`RunSpend.free`): the cap, less what was spent and what is
reserved; `none` with no cap. -/
def free (r : RunSpend) : Option Cost :=
  r.cap.map (· - r.spent - r.reserved)

/-- Whether the run spent its cap (`RunSpend.spent_out`): it has a cap, nothing is free and no
launch holds a reservation. -/
def spentOut (r : RunSpend) : Bool :=
  r.held.isEmpty && match r.free with
    | some left => decide (left ≤ 0)
    | none => false

/-- The reservation of `amount` for the task of `key`, granted. -/
def hold (r : RunSpend) (key : Key) (amount : Cost) : RunSpend × RunGrant :=
  ({ r with held := r.held ++ [(key, amount)] }, .granted (some amount))

/-- A reservation that does not fit what is free, `left`: all of it when no launch holds a
reservation, else a wait. -/
def rest (r : RunSpend) (key : Key) (left : Cost) : RunSpend × RunGrant :=
  if r.held.isEmpty then r.hold key left else (r, .waits)

/-- The reservation of a launch of the task of `key` (`RunSpend.try_reserve`, which
`RunSpend.reserve` asks again while it answers `waits`), which may cost
`need`: the launch's cost cap under the task's spend cap (`Spend.limit`), `none` when neither
is set. With no cap, the launch is granted with no amount and nothing is held. With nothing
free, the launch waits while another launch holds a reservation, and else finds the run spent
out. Else it reserves `need` when that fits what is free, and else what `rest` gives. -/
def reserve (r : RunSpend) (key : Key) (need : Option Cost) : RunSpend × RunGrant :=
  match r.free with
  | none => (r, .granted none)
  | some left =>
    if left ≤ 0 then (r, if r.held.isEmpty then .spentOut else .waits)
    else
      match need with
      | some n => if n ≤ left then r.hold key n else r.rest key left
      | none => r.rest key left

/-- What the settle of a launch round of the task of `key` that reported `reported` charges the
run: what the round reported, or, when its cost is not known, the reservation of the key
(`reservationOf`), 0 when it holds none, as for a run with no cap. -/
def charge (r : RunSpend) (key : Key) (reported : Option Cost) : Cost :=
  reported.getD (reservationOf key r.held)

/-- The settle of a launch round of the task of `key` that reported `reported`, a cost or `none`
when its cost is not known (`RunSpend.settle`): the key's reservation is no longer held, and the
run spent what the settle charges (`charge`). What a round reports is the money its credential
was charged (`charged`). -/
def settle (r : RunSpend) (key : Key) (reported : Option Cost) : RunSpend :=
  { r with spent := r.spent + r.charge key reported, held := r.held.filter (·.1 != key) }

end RunSpend

/-- How a credential's table declares it is charged (`billing` of `[credentials.<name>]`):
`metered`, money for each call (`"metered"`), or `flatRate`, no money for a call (`"flat-rate"`). -/
inductive Billing where
  | metered
  | flatRate
  deriving DecidableEq, Repr

/-- Whether a launch on a credential is charged money for each call (`is_metered`): as its table
declares (`declared`, its `billing`), or, when it declares nothing (`none`), as its coding agent's
backend says of it for the launch's model (`judged`, `Backend.metered`). What the table declares
wins. -/
def isMetered (declared : Option Billing) (judged : Bool) : Bool :=
  match declared with
  | some .metered => true
  | some .flatRate => false
  | none => judged

/-- What a launch round reports it cost (`LaunchResult.cost_usd` as `Backend.run` returns it), which
its settles take (`Spend.settle`, `RunSpend.settle`): the money its credential was charged. On a
metered credential (`metered`, `isMetered`) that is what its coding agent reported, `agent`, `none`
when it is not known. On a flat-rate login it is a known 0, whatever the agent reported
(`LaunchResult.as_flat_rate`). -/
def charged (metered : Bool) (agent : Option Cost) : Option Cost :=
  if metered then agent else some 0

namespace Spend

/-- The reservation of the next launch round of the task of `key`, a task with this spend, under
the run spend cap `r` (`Spend.reserve`, one ask of `RunSpend.reserve`, which it asks again while
the answer is `waits`). On a metered credential (`metered`, `isMetered`) the round reserves
the cost cap `limit` gives of its own cost cap `own`. On a flat-rate login it reserves 0, for it
costs 0: it is granted while the run has something free, as any round is. -/
def reserve (s : Spend) (r : RunSpend) (key : Key) (own : Option Cost) (metered : Bool) : RunSpend × RunGrant :=
  r.reserve key (if metered then s.limit own else some 0)

/-- The cost cap of the next launch round once its reservation was granted `grant`, `none` for a
run with no cap (the `max_budget_usd` of the limits `Spend.reserve` returns): on a metered
credential the smallest of its own, what the task may still spend and the grant (`limitUnder`); on
a flat-rate login none, for the round costs 0. -/
def costCap (s : Spend) (own : Option Cost) (grant : Option Cost) (metered : Bool) : Option Cost :=
  if metered then s.limitUnder own grant else none

end Spend

/-- What a launch reports it cost with the subagents of its coding agent
(`LaunchResult.cost_usd`): what its own session reported, `parent`, and what each subagent
reported, `children`, together; `none`, not known, when any of them is. A coding agent whose
own report holds its subagents' costs has no child to add. -/
def withChildren (parent : Option Cost) (children : List (Option Cost)) : Option Cost :=
  (CostTotal.sum ((parent :: children).map CostTotal.of)).reported

/-! ## A confinement's paths, filled in for a task call -/

/-- A field a path of a confinement may name: the task call's unit (its key when it has none),
its key, or its kind. -/
inductive Field where
  | unit
  | key
  | kind
  deriving DecidableEq, Repr

/-- A piece of a segment of a path template: text, or a field. -/
inductive Piece where
  | lit (text : String)
  | field (f : Field)
  deriving DecidableEq, Repr

/-- Whether a piece is text. -/
def Piece.literal : Piece → Bool
  | .lit _ => true
  | .field _ => false

/-- A piece with the call's values (`v`) filled in. -/
def Piece.fill (v : Field → String) : Piece → String
  | .lit text => text
  | .field f => v f

/-- A path of a confinement as a template: its segments, each its pieces in order. A field is
exactly `{unit}`, `{key}` or `{kind}`: a format spec or a conversion, which would change what the
value fills in, is refused before a template is read into pieces. -/
abbrev Template := List (List Piece)

/-- A segment of a template with the call's values filled in. -/
def fillSegment (v : Field → String) (seg : List Piece) : String :=
  String.join (seg.map (Piece.fill v))

/-- Whether a character is a control character: below U+0020 (C0), U+007F (DEL), or from U+0080
to U+009F (C1). A lone surrogate, which the code refuses too, is no `Char`. -/
def controlChar (c : Char) : Bool :=
  c.toNat < 0x20 || (0x7f ≤ c.toNat && c.toNat ≤ 0x9f)

/-- `fillable(value)`: whether a value of the task call may fill a field of a confinement's path: a name
of one segment, not empty, not dots alone (`.`, `..`), with no `/`, `\` or control character. -/
def fillable (value : String) : Bool :=
  !value.toList.isEmpty && !value.toList.all (· == '.') &&
    value.toList.all fun c => c != '/' && c != '\\' && !controlChar c

/-- The fields a template names, in its order. -/
def Template.fields (t : Template) : List Field :=
  t.flatMap fun seg => seg.filterMap fun p =>
    match p with
    | .field f => some f
    | .lit _ => none

/-- `fill_path(template, values)`: a template's segments with the call's values filled in; `none`
when a value of a field it names does not fit. -/
def fillPath (v : Field → String) (t : Template) : Option (List String) :=
  if t.fields.all (fun f => fillable (v f)) then some (t.map (fillSegment v)) else none

/-- A template's declared parent: its segments before the first that names a field
(`declaredParent` of `Remote/Confine.lean` reads it from a template's text). -/
def Template.parent (t : Template) : List String :=
  (t.takeWhile (·.all Piece.literal)).map (fillSegment fun _ => "")

/-- Whether a template names no field: a whole path. -/
def Template.whole (t : Template) : Bool :=
  t.all (·.all Piece.literal)

/-- `is_hole(template, hidden)`: whether a path of a confinement's `read` is a hole of a hidden
path `h`: the hidden path, then one segment that is exactly a field
(`/srv/project/sessions/{unit}`). -/
def Template.holeOf (h : List String) (t : Template) : Bool :=
  t.parent == h && t.length == h.length + 1 &&
    match t.getLast? with
    | some [.field _] => true
    | _ => false

/-- `clear_of_hide(path, hide, mount)`: whether a path of the worker's host that a confinement
shows (of its `read`, or a mount's when `mount`) keeps clear of every hidden path (`hide`),
whatever the values of a task call: a whole path lies in no hidden path, and a mount's holds none
either (a mount shows its path whole; a path of `read` that holds one is shown entry by entry); a
path with a field has its declared parent apart from every hidden path, but for a path of `read`
that is a hole of a hidden path that holds no other. -/
def clearOfHide (hide : List (List String)) (mount : Bool) (t : Template) : Bool :=
  hide.all fun h =>
    if t.whole then !h.isPrefixOf t.parent && (!mount || !t.parent.isPrefixOf h)
    else (!h.isPrefixOf t.parent && !t.parent.isPrefixOf h) ||
      (!mount && t.holeOf h && hide.all fun o => o == h || !h.isPrefixOf o)

/-- What `fill_confinement` makes of the paths of the worker's host a confinement's `read` shows
(`read`), for a task call's values (`v`): each filled in (`fillPath`), those shown as they are
apart from its holes (`Template.holeOf` a hidden path), which it keeps apart and the run hands
the worker on the launch frame, the only holes the worker shows; `none` when a
value does not fit. -/
def fillHoles (v : Field → String) (hide : List (List String)) : List Template → Option (List (List String) × List (List String))
  | [] => some ([], [])
  | t :: rest =>
    match fillPath v t, fillHoles v hide rest with
    | some p, some (shown, holes) => if hide.any (t.holeOf ·) then some (shown, p :: holes) else some (p :: shown, holes)
    | _, _ => none

end Contraagent
