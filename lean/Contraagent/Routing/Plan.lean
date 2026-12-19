import Contraagent.Backends.Launch

/-!
# The caps of money that refuse a route

What `_money_problem` of `src/contraagent/_internal/routing/plan.py` decides: whether the caps of
money that hold on a kind's tasks refuse a route of the kind's chain before anything launches, and
why. `_route_problem` asks it of each credential the route may launch with, the route's own or
each member of a pool in the pool's order, and the route is refused for the first that is refused
(`routeMoneyProblem`). `check_credentials` and `contraagent check` ask it of every route of each
kind's chain, the primary and every failover hop.

The caps of money are a kind's spend cap (`max_spend_usd`) and the cost cap of each of its launches
(`max_budget_usd`), which its `KindConfig` holds, and the run spend cap (`max_run_spend_usd`). They
count a launch's cost, the money its credential is charged (`charged`), so they refuse a route only
on a metered credential (`isMetered`: as the credential's table declares, else as `Backend.metered`
says): a launch on a flat-rate login costs 0, whatever its coding agent reports. On a metered credential a route is refused when a cap of money could not
count what its launches cost, or the run spend cap could not reserve it: under a spend cap, the
task's or the run's, when its coding agent reports no cost (`Backend.reports_cost`); under any cap
of money, when each of its calls reports a cost of 0 whatever it used, or a cost the coding agent's
price table does not give (`Backend.zero_cost_problem`: a model opencode's catalogue prices at 0,
a model of Claude Code that is not one of Claude's), for what such a call cost is not known; and
under the run spend cap, when the kind has neither `max_spend_usd` nor `max_budget_usd`, for each
round on it would reserve all that the run may still spend. What the backend says of the route and
of each credential, for the route's model, and what each credential's table declares of its billing,
is an argument (`MoneyFacts`).

Left out: the other refusals of `_route_problem`, which come before the money's on a route and on
each member (a credential that is not defined or lacks a trait the task requires, a light launch
its coding agent cannot run, a tool it cannot deny, a credential it cannot use or keep apart), how
a backend tells a metered credential, or a call that reports 0, and the words of each refusal.
-/

namespace Contraagent

/-- The caps of money of a kind (`KindConfig`): its spend cap (`max_spend_usd`) and the cost cap of
each of its launches (`max_budget_usd`), `none` when unset. -/
structure KindConfig where
  maxSpendUsd : Option Cost := none
  maxBudgetUsd : Option Cost := none
  deriving DecidableEq, Repr

/-- What is known of one credential a route may launch with, for the route's model: the
credential's label; the billing its table declares (`billing`), `none` for none; whether the
route's backend says a launch on it is charged money for each call (`Backend.metered`); and whether
each of its calls reports a cost of 0 whatever it used, or a cost the coding agent's price table
does not give (`Backend.zero_cost_problem` gives a reason). -/
structure MoneyFacts where
  label : String
  declared : Option Billing := none
  judged : Bool
  zeroCost : Bool
  deriving DecidableEq, Repr

/-- Whether a launch on the credential is charged money for each call: as its table declares, else
as its backend says (`isMetered`). -/
def MoneyFacts.metered (facts : MoneyFacts) : Bool :=
  isMetered facts.declared facts.judged

/-- Why the caps of money refuse a route on a credential. `noCost`: a spend cap holds, and the
route's coding agent reports no cost to count it by. `zeroCost`: a cap of money holds, and each
call reports a cost of 0 or one the agent's prices do not give. `uncapped`: the run spend cap
holds, and the kind has no cost cap for its rounds to reserve. -/
inductive MoneyProblem where
  | noCost
  | zeroCost
  | uncapped
  deriving DecidableEq, Repr

namespace KindConfig

/-- Whether a spend cap holds on a task of the kind in a run whose run spend cap is `runCap`
(`_spend_cap` gives one): the task's (`max_spend_usd`), else the run's. -/
def spendCapped (k : KindConfig) (runCap : Option Cost) : Bool :=
  k.maxSpendUsd.isSome || runCap.isSome

/-- Whether a cap of money caps what a launch of the kind costs (`capped` of `_money_problem`): a
spend cap, or the kind's `max_budget_usd`. -/
def capped (k : KindConfig) (runCap : Option Cost) : Bool :=
  k.spendCapped runCap || k.maxBudgetUsd.isSome

end KindConfig

/-- Why the caps of money that hold on a task of kind `k`, in a run whose run spend cap is `runCap`
(`none` for none), refuse a route whose coding agent reports a cost or not (`reportsCost`,
`Backend.reports_cost`), on a credential of which its backend says `facts` (`_money_problem`);
`none` when they do not. -/
def moneyProblem (k : KindConfig) (runCap : Option Cost) (reportsCost : Bool) (facts : MoneyFacts) :
    Option MoneyProblem :=
  if !k.capped runCap && runCap.isNone then none
  else if !facts.metered then none
  else if k.spendCapped runCap && !reportsCost then some .noCost
  else if k.capped runCap && facts.zeroCost then some .zeroCost
  else if runCap.isSome && k.maxSpendUsd.isNone && k.maxBudgetUsd.isNone then some .uncapped
  else none

/-- Why the caps of money refuse a route of kind `k`, in a run whose run spend cap is `runCap`, whose
coding agent reports a cost or not (`reportsCost`), launching with the credentials of which its
backend says `members`: its own, or a pool's members in the pool's order (`_route_problem`). The
label of the first credential that is refused, and why; `none` when none is. -/
def routeMoneyProblem (k : KindConfig) (runCap : Option Cost) (reportsCost : Bool) (members : List MoneyFacts) :
    Option (String × MoneyProblem) :=
  members.findSome? fun facts => (moneyProblem k runCap reportsCost facts).map (facts.label, ·)

end Contraagent
