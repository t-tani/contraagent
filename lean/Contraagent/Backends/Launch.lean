import Contraagent.Dispatch.Task

/-!
# The stops of a launch, and the spend cap of a task

What `Stop` of `src/contraagent/_internal/backends/launch.py` names: why one launch of a
coding agent ended. The result of a task holds one of these, or one of a task's own
(`Stop.named`): `partial`, `skipped`, `deferred`, `cancelled` or `duplicate_key`.

What `Spend` of the same module decides: whether a task may launch again, with the
cost cap of that launch, given its kind's `max_spend_usd` and what its launches spent so
far. Every launch of the task asks it first: the first round of each hop, each correction
or continuation round, and the first hop of each fresh attempt.

Left out: everything else of a launch (its command, its other limits and its transcript),
and how a launch's cost is read: a route whose coding agent reports no cost is refused for
a kind with a spend cap before anything launches, so every launch reports one.
-/

namespace Contraagent

/-- The stops a launch ends with (the members of `Stop` in `launch.py`), in its order. -/
def launchStops : List Stop :=
  ["completed", "timeout", "max_turns", "budget", "context_budget", "stalled", "auth_failed", "api_error",
    "rate_limited", "refused", "aborted", "denied", "error", "no_output", "launch_failed", "invalid_output",
    "invalid_input", "credential_mismatch"]

/-- A sum of money that launches spend (`cost_usd`), in a unit left open: costs are added,
taken from each other and compared, nothing else. -/
abbrev Cost := Int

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

end Spend

end Contraagent
