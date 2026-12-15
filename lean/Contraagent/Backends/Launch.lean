import Contraagent.Dispatch.Task
import Contraagent.Runs.Spend

/-!
# The stops of a launch, the spend cap of a task and the run spend cap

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
grant (`Spend.limitUnder`). After the launch, its reservation is settled with what it cost
(`settle`).

Left out: everything else of a launch (its command, its other limits and its transcript),
how a launch's cost is read (a route whose coding agent reports no cost is refused for a kind
with a spend cap, and for every kind of a run with a run spend cap, before anything launches,
so every launch reports one), the threads that share a `RunSpend` (each call is one step), and
how long a waiting launch waits.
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

/-- The spend after a launch that cost `cost` (`Spend.charge`). -/
def charge (s : Spend) (cost : Cost) : Spend :=
  { s with spent := s.spent + cost }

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

/-- The settle of a launch of the task of `key` that cost `cost` (`RunSpend.settle`): the key's
reservation is no longer held, and the run spent `cost` more. -/
def settle (r : RunSpend) (key : Key) (cost : Cost) : RunSpend :=
  { r with spent := r.spent + cost, held := r.held.filter (·.1 != key) }

end RunSpend

end Contraagent
