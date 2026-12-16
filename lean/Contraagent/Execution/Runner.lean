import Contraagent.Backends.Launch
import Contraagent.Routing.Router

/-!
# One attempt of an agent task, and the attempts after it

What `AgentRunner` and `RetryingRunner` of `src/contraagent/_internal/execution/runner.py`
decide: the hops an attempt launches on along its kind's failover chain
(`_run_with_failover`), the hops it passes over because their credential rests (`_usable`),
when it is deferred instead (`deferral`, `_passed_over`), which launch's result is the
attempt's (`_own`), and whether a fresh attempt follows (`RetryingRunner.run`). Before each
round the walk asks the task's spend cap (`Spend`), which every attempt of the task shares:
once the task spent its cap, no later hop launches and no fresh attempt follows. The run spend
cap (`RunSpend`), which the launches of every task share, is asked twice in a round: as the
round begins, before anything else of it, whether the run spent its cap, and before the launch,
what the reservation of the launch's cost gives. Once the run spent its cap, at either point,
the attempt ends, with the result of its last launch, or deferred when it launched nothing
(`Walk.runSpentOut`); a round that finds it spent out as it begins does not ask the breaker for
a hop, so the attempt takes no probe it would not use. No fresh attempt follows a deferred
attempt, nor one after which the run spent its cap (`AttemptResult.afterRunSpend`).

A launch whose agent ended its turn while the task's life held a question whose answer no
session was handed (`Launched.asked`) ends the attempt with the stop `asked` and the question's
number (`AttemptResult.waiting`): the queue holds the task until the answer comes, and no fresh attempt
follows. Once the answer came, the runner goes on with the same attempt (`RetryConfig.continued`):
its session resumed, or, where it cannot be, a fresh session told the life's questions and their
answers; the task's spend, its attempts and its life go on as they were. The prompt of the round
that goes on is left out, and so is where its walk goes on: the code pins it to the hop it asked
on and asks that hop's rests, the spend caps and the breaker as of any round.

One round of the code's loop is `choose`, up to the launch, and `landed`, after it. Both
take what the round reads from outside (`HopOutside`): whether the run spent its run spend cap
as the round began, whether the task was cancelled, the clock, which credentials rest, what the
reservation under the run spend cap gave, what the launch gives, given the task's spend before
it, and what other tasks did to the breaker meanwhile. A launch here is one hop: its rounds (`run_checked`) ask the spend cap each, and
the launch's cost is theirs together; the reservation is that of its first round. Left out:
a task of a kind with no chain, the members of a credential pool on one hop, the checks
before the first hop, the reservations of a hop's later rounds and their settles, which
`Backends/Launch.lean` describes, the tokens, the times and the reasons.
-/

namespace Contraagent

/-- Why the credential of a hop rests (`Rest`): on its quota, which ends, or because a
launch as it was refused (`auth_failed`), for the rest of the run. -/
inductive RestWhy where
  | quota
  | refused
  deriving DecidableEq, Repr

/-- A hop an attempt passed over without a launch (`SkippedHop`): its label, and why its
credential rests. -/
structure SkippedHop where
  route : String
  why : RestWhy
  deriving DecidableEq, Repr

/-- One launch on one route (`Hop`): the route's label, how the launch ended and what it
cost (`cost_usd`). -/
structure Hop where
  route : String
  stop : String
  cost : Cost := 0
  deriving DecidableEq, Repr

/-- What one launch on a route gave (`_run_once`), as the walk reads it. `signalled`: a
signal from outside ended it (`_signalled`). `stopping`: the run's stop had begun as it ended
(`live_processes.launches_refused`). `safetyStop`: it ended well with a safety stop
its kind fails over on (`_safety_failover`). `retryAfterS`: the time a 429 stated. `cost`:
what its rounds were charged together (`Spend.settle`): what each reported it cost, or, for a
round whose cost was not known, its cost cap. `asked`: the number of a question
of the task's life whose answer no session was handed as its agent ended its turn, but for those
whose answer round the attempt gave (`_unanswered`), `none` when there is none. -/
structure Launched where
  stop : String
  ok : Bool
  signalled : Bool := false
  stopping : Bool := false
  safetyStop : Bool := false
  retryAfterS : Option Duration := none
  cost : Cost := 0
  asked : Option Nat := none
  deriving Repr

/-- The result of an attempt, with the fields of `TaskResult` the walk decides: the label
of the route it ran on, each launch, and each hop passed over. A deferred result has stop
`deferred`; `skippedHops` are the rests of its cause, or its `cause` is `run_spend`. A result with stop `asked` holds the number of the
question whose answer the attempt waits for (`question`). -/
structure AttemptResult where
  ok : Bool
  stop : String
  route : String := ""
  hops : List Hop := []
  skippedHops : List SkippedHop := []
  retryable : Bool := true
  cause : Option DeferralCause := none
  question : Option Nat := none
  deriving DecidableEq, Repr

/-- The attempt's result once its last launch ended its turn while the question `asked` had no
answer: the stop `asked`, with the question. A launch with no such question leaves it as it is. -/
def AttemptResult.waiting (result : AttemptResult) : Option Nat → AttemptResult
  | some n => { result with ok := false, stop := Stop.asked, question := some n }
  | none => result

/-- What one round of the walk reads from outside. `runSpent`: whether the run spent its run
spend cap as the round begins (`RunSpend.spent_out`, which `_run_with_failover` asks first,
beside the task's spend cap); `false`, the default, for a run with no cap or one that did not
spend it. `cancelled`: `stop_requested()` as the round begins. `stopping`: whether the run's
stop had begun as the round begins (`live_processes.launches_refused`). `now`: the clock as the hop is picked and its launch begins. `rest`: why the
credential of a route rests now, `none` when it does not. `grant`: what the reservation under
the run spend cap gave before the launch, once it no longer waits (`RunSpend.reserve`): `some
amount` when it was granted, with `amount` the most the launch may cost by the run's cap, or
`none` for a run with no cap, the default; `none` when the run spent its cap. `launch`: what a
launch on a route gives, given the task's spend before it; it runs under the cost cap
`Spend.limitUnder` gives of that spend and the grant. `meanwhile`: what other tasks did to the
breaker during the launch. `ended`: the clock after the launch. -/
structure HopOutside where
  runSpent : Bool := false
  cancelled : Bool := false
  stopping : Bool := false
  now : Time
  rest : Route → Option RestWhy := fun _ => none
  grant : Option (Option Cost) := some none
  launch : Route → Spend → Launched
  meanwhile : RouterState → RouterState := id
  ended : Time

/-- An attempt's own record of its walk (the locals of `_run_with_failover`). `hops`: its
429s. `pinned`: the hop of its own walk, after a failure other than a 429 or a hop passed
over. `walk`: the stop that moved it to `pinned`. `trail`: its launches. `skipped`: the
hops it passed over. `last`: the result of its last launch. `ran`: the result and the
label of the last launch that was not refused for its credential. `spend`: the task's spend
cap and what its launches spent, those of earlier attempts too. -/
structure Walk where
  hops : Nat := 0
  pinned : Option Route := none
  walk : String := ""
  trail : List Hop := []
  skipped : List SkippedHop := []
  last : Option AttemptResult := none
  ran : Option (AttemptResult × String) := none
  spend : Spend := {}

/-- The stops after which another hop cannot help (`NO_FAILOVER`). -/
def noFailover : List String := ["invalid_input", "credential_mismatch"]

/-- The stops after which no fresh attempt follows (`NOT_RETRIED`). -/
def notRetried : List String := ["refused", "invalid_input", "auth_failed", Stop.cancelled]

/-- The stop a resting hop passes a task on as (`_rest_stop`). -/
def RestWhy.stop : RestWhy → String
  | .quota => "rate_limited"
  | .refused => "auth_failed"

/-- Whether one of the hops passed over rests on its quota (`_quota_rest`). -/
def quotaRest (skipped : List SkippedHop) : Bool :=
  skipped.any (·.why == .quota)

/-- A failed launch moves its task to the next hop, unless another hop cannot fix it or a
signal from outside ended it (`_fails_over`). -/
def Launched.failsOver (launched : Launched) : Bool :=
  !launched.ok && !noFailover.contains launched.stop && !launched.signalled

/-- The stop a launch moves its task on as, choosing the hop after it: `refused` for a
launch that ended well with a safety stop. -/
def Launched.movesAs (launched : Launched) : String :=
  if launched.ok && launched.safetyStop then "refused" else launched.stop

/-- The result of a task that launched nothing, every hop it could take resting
(`_passed_over`): deferred when one of the rests is a quota rest, else failed
`auth_failed`. -/
def passedOver (skipped : List SkippedHop) : AttemptResult :=
  if quotaRest skipped then { ok := false, stop := Stop.deferred, skippedHops := skipped }
  else { ok := false, stop := "auth_failed", skippedHops := skipped }

/-- The attempt's result when its chain ends on `result` (`_own`): that of the last launch
that was not refused for its credential, when `result` is a hop refused after it. -/
def own (result : AttemptResult) (ran : Option (AttemptResult × String)) : AttemptResult :=
  match ran with
  | some (ownResult, label) =>
    if result.stop == "auth_failed" then
      { ownResult with hops := result.hops, skippedHops := result.skippedHops, route := label }
    else result
  | none => result

/-- The walk after a launch on the route of `label` that gave `launched`: one more launch
on its trail, the launch's result as its last, and as the last that ran unless the launch
was refused for its credential; the task's spend charged with what it cost. -/
def Walk.launchedOn (w : Walk) (label : String) (launched : Launched) : Walk :=
  let trail := w.trail ++ [{ route := label, stop := launched.stop, cost := launched.cost }]
  let result : AttemptResult :=
    { ok := launched.ok, stop := launched.stop, hops := trail, skippedHops := w.skipped }
  { w with
    trail := trail
    last := some result
    ran := if launched.stop == "auth_failed" then w.ran else some (result, label)
    spend := w.spend.charge launched.cost }

/-- The result of the walk's last launch, as the attempt's: on the route of `label`. -/
def Walk.ended (w : Walk) (label : String) : AttemptResult :=
  match w.last with
  | some result => { result with route := label }
  | none => { ok := false, stop := "error", route := label }

/-- The attempt's result when the task spent its spend cap before a round
(`Spend.admits`): that of its last launch, on the route of that launch, or `budget` when it
launched nothing. No fresh attempt follows (`AttemptResult.afterSpend`). -/
def Walk.spentOut (w : Walk) : AttemptResult :=
  match w.last, w.trail.getLast? with
  | some last, some hop => own { last with route := hop.route } w.ran
  | some last, none => own last w.ran
  | none, _ => { ok := false, stop := "budget", hops := w.trail, skippedHops := w.skipped }

/-- The attempt's result when the run spent its run spend cap before a round or before its
launch (`RunSpend.spent_out`): that of its last launch, as when the task spent its own cap
(`Walk.spentOut`), or, when it launched nothing, deferred with cause `run_spend`. The journal
does not get a deferred attempt, and no fresh attempt follows it. -/
def Walk.runSpentOut (w : Walk) : AttemptResult :=
  match w.last with
  | some _ => w.spentOut
  | none => { ok := false, stop := Stop.deferred, skippedHops := w.skipped, cause := some runSpendCause }

/-- What an attempt cost: its launches' costs together. -/
def AttemptResult.cost (result : AttemptResult) : Cost :=
  (result.hops.map (·.cost)).sum

/-- The result of an attempt that began with the task's spend at `spend`
(`RetryingRunner.run`): no fresh attempt follows one after which the task spent its cap. -/
def AttemptResult.afterSpend (result : AttemptResult) (spend : Spend) : AttemptResult :=
  if (spend.charge result.cost).admits then result else { result with retryable := false }

/-- The result of an attempt after which the run spent its run spend cap when `runSpent`
(`RetryingRunner.run`, which asks `RunSpend.spent_out` as the attempt ends): no fresh attempt
follows it. The task's result is then this attempt's, its reason naming the cap; the reasons
are left out. -/
def AttemptResult.afterRunSpend (result : AttemptResult) (runSpent : Bool) : AttemptResult :=
  if runSpent then { result with retryable := false } else result

namespace RouterConfig

/-- The label of a route of the chain (`label_of`). -/
def labelOf (cfg : RouterConfig) (route : Route) : String :=
  match cfg.indexOf route with
  | some index => cfg.label index
  | none => ""

/-- `route`, or the first hop after it whose credential does not rest (`_usable`), with
the hops passed over added to `skipped`; `none` when every one rests. A hop after a resting
one is for `stop`, or for the rest's own stop when `stop` is empty. `fuel`: the hops the
chain has. -/
def usable (cfg : RouterConfig) (rest : Route → Option RestWhy) (stop : String) :
    Nat → Route → List SkippedHop → Option Route × List SkippedHop
  | 0, _, skipped => (none, skipped)
  | fuel + 1, here, skipped =>
    match rest here with
    | none => (some here, skipped)
    | some why =>
      let skipped := skipped ++ [{ route := cfg.labelOf here, why := why }]
      match cfg.nextRouteAfter here (if stop.isEmpty then why.stop else stop) with
      | none => (none, skipped)
      | some next => cfg.usable rest stop fuel next skipped

/-- Why a task cannot launch now (`deferral`): the hops it would pass over, when every hop
it could take, from the one the breaker picks, is on a resting credential and one of them
rests on its quota. `none` when a hop does not rest, the chain is exhausted, or only
refused credentials rest. -/
def deferral (cfg : RouterConfig) (now : Time) (rest : Route → Option RestWhy) (s : RouterState) :
    Option (List SkippedHop) :=
  match (cfg.pick now false s).2 with
  | none => none
  | some route =>
    match cfg.usable rest "" cfg.routes.length route [] with
    | (some _, _) => none
    | (none, skipped) => if quotaRest skipped then some skipped else none

/-- A round of the walk up to its launch: the attempt's result when it ends here, else the
walk and the route to launch on. A cancelled task launches no later hop, and no task does once
the run's stop began; the route is the task's own hop or the one the breaker picks; a hop whose
credential rests is passed over. -/
def choose (cfg : RouterConfig) (out : HopOutside) (w : Walk) (s : RouterState) :
    RouterState × (AttemptResult ⊕ (Walk × Route)) :=
  match (if out.cancelled || out.stopping then w.last else none) with
  | some last => (s, .inl (own last w.ran))
  | none =>
    let (s, route) := match w.pinned with
      | some pinned => (s, some pinned)
      | none => cfg.pick out.now true s
    match route with
    | none => (s, .inl { ok := false, stop := "rate_limited", hops := w.trail })
    | some route =>
      match cfg.usable out.rest w.walk cfg.routes.length route w.skipped with
      | (none, skipped) =>
        (s, .inl (match w.last with
          | none => passedOver skipped
          | some last => own { last with skippedHops := skipped } w.ran))
      | (some usable, skipped) =>
        let pinned := if usable.identity == route.identity then w.pinned else some usable
        (s, .inr ({ w with skipped := skipped, pinned := pinned }, usable))

/-- Whether a launch on `route` that met no 429 moves its task alone to the next hop: it
failed with a stop another hop may fix, or it ended well with a safety stop and the chain
has a hop for refusals after `route`; never once the run's stop had begun. -/
def movesOn (cfg : RouterConfig) (route : Route) (launched : Launched) : Bool :=
  !launched.stopping && launched.stop != "rate_limited" &&
    (launched.failsOver || (launched.ok && launched.safetyStop && (cfg.nextRouteAfter route "refused").isSome))

/-- A round of the walk after its launch on `route`: the attempt's result when it ends
here, else the walk for the next round. A failure other than a 429 moves the task alone to
the next hop for its stop; a launch that neither failed over nor met a 429 ends the
attempt, and tells the breaker when it ended well (with the stop `asked` when its agent ended its
turn while the task's life held a question whose answer no session was handed); a 429 moves the breaker, and the task
goes on with the breaker, or by itself when it is on its own walk. -/
def landed (cfg : RouterConfig) (out : HopOutside) (w : Walk) (route : Route) (s : RouterState) :
    RouterState × (AttemptResult ⊕ Walk) :=
  let label := cfg.labelOf route
  let launched := out.launch route w.spend
  let s := out.meanwhile s
  let w := w.launchedOn label launched
  if cfg.movesOn route launched then
    match cfg.nextRouteAfter route launched.movesAs with
    | none => (s, .inl (own (w.ended label) w.ran))
    | some next => (s, .inr { w with pinned := some next, walk := launched.movesAs })
  else if launched.stop != "rate_limited" then
    (if launched.ok then cfg.succeeded s (some route) (some out.now) else s, .inl ((w.ended label).waiting launched.asked))
  else
    let limited := cfg.rateLimited out.ended s (some route) launched.retryAfterS (some out.now)
    let w := { w with hops := w.hops + 1 }
    match w.pinned with
    | some _ =>
      match cfg.nextRouteAfter route "rate_limited" with
      | none => (limited.1, .inl (own (w.ended label) w.ran))
      | some next => (limited.1, .inr { w with pinned := some next, walk := "rate_limited" })
    | none =>
      if limited.2.isEmpty || w.hops ≥ cfg.routes.length then (limited.1, .inl (w.ended label))
      else (limited.1, .inr w)

/-- The rounds of the walk (`_run_with_failover`'s loop): the breaker after them and the
attempt's result, `none` when `fuel` rounds did not end it. `outside` gives what each
round reads, by the number of launches before it. A round begins by asking the task's spend
cap: once the task spent it, the attempt ends (`Walk.spentOut`). It then asks whether the run
spent its run spend cap, and before its launch it reserves under that cap: once the run spent
it, at either point, the attempt ends (`Walk.runSpentOut`). -/
def walk (cfg : RouterConfig) (outside : Nat → HopOutside) :
    Nat → Walk → RouterState → RouterState × Option AttemptResult
  | 0, _, s => (s, none)
  | fuel + 1, w, s =>
    let out := outside w.trail.length
    if !w.spend.admits then (s, some w.spentOut) else
    if out.runSpent then (s, some w.runSpentOut) else
    match cfg.choose out w s with
    | (s, .inl result) => (s, some result)
    | (s, .inr (w, route)) =>
      match out.grant with
      | none => (s, some w.runSpentOut)
      | some _ =>
        match cfg.landed out w route s with
        | (s, .inl result) => (s, some result)
        | (s, .inr w) => cfg.walk outside fuel w s

/-- The rounds an attempt takes at most: its 429s on the breaker's hops, then its own walk
down the chain. -/
def rounds (cfg : RouterConfig) : Nat :=
  2 * cfg.routes.length + 1

/-- One attempt of a task on its kind's chain (`_run_with_failover`), the task's spend
being `spend` as it begins; `runSpent`: whether the run spent its run spend cap as the attempt
ends, which `RetryingRunner.run` asks then. -/
def runWithFailover (cfg : RouterConfig) (outside : Nat → HopOutside) (spend : Spend) (runSpent : Bool)
    (s : RouterState) : RouterState × Option AttemptResult :=
  let (s, result) := cfg.walk outside cfg.rounds { spend := spend } s
  (s, result.map fun r => (r.afterSpend spend).afterRunSpend runSpent)

end RouterConfig

/-- The result of an attempt of a task that was cancelled (the end of `AgentRunner.run`):
one that did not end well ends `cancelled`, and no fresh attempt follows it. -/
def AttemptResult.whenCancelled (result : AttemptResult) (cancelled : Bool) : AttemptResult :=
  if cancelled && !result.ok then { result with stop := Stop.cancelled, retryable := false } else result

/-- The result of an attempt that ended once the run's stop had begun (the end of
`AgentRunner.run`, which asks `live_processes.launches_refused` then): one that did not end well is
not retryable, so no fresh attempt follows it. -/
def AttemptResult.whenStopping (result : AttemptResult) (stopping : Bool) : AttemptResult :=
  if stopping && !result.ok then { result with retryable := false } else result

/-- What a kind gives its attempts (`KindConfig`): the fresh attempts after the first
(`retries`), and whether a task stopped on its turn cap gets no more turns the next time
(`max_turns_growth` is 1). -/
structure RetryConfig where
  retries : Int := 0
  sameTurnCap : Bool := true
  deriving Repr

namespace RetryConfig

/-- Whether a fresh attempt may follow an attempt that ended on `result`
(`RetryingRunner.run`): not after one that ended well, was deferred, waits for an answer
(`asked`), ended on a stop that another launch cannot change, or is not retryable, as one after
which the task spent its spend cap or the run its run spend cap is not. -/
def again (cfg : RetryConfig) (result : AttemptResult) : Bool :=
  !(result.stop == Stop.deferred || result.stop == Stop.asked || result.ok || notRetried.contains result.stop ||
    (result.stop == "max_turns" && cfg.sameTurnCap) || !result.retryable)

/-- The attempts of a task from attempt `attempt` on, `left` of them at most: the
surroundings after them, the result of each attempt that a fresh attempt follows, which the
runner journals as the fresh attempt follows (`on_attempt`), in order, and the task's result,
the last attempt's, which is the queue's to journal as it ends the task (`Run.queue`). `run`
gives the result of each attempt by its number, and what the attempt did to the surroundings.
A deferred attempt launched nothing: nothing journals it. -/
def attemptsFrom {σ : Type} (cfg : RetryConfig) (run : Nat → σ → σ × AttemptResult) :
    Nat → Nat → σ → σ × List AttemptResult × Option AttemptResult
  | 0, _, surroundings => (surroundings, [], none)
  | left + 1, attempt, surroundings =>
    let (surroundings, result) := run attempt surroundings
    if result.stop == Stop.deferred then (surroundings, [], some result)
    else if cfg.again result && left > 0 then
      let (surroundings, journaled, last) := cfg.attemptsFrom run left (attempt + 1) surroundings
      (surroundings, result :: journaled, last)
    else (surroundings, [], some result)

/-- The attempts of a task (`RetryingRunner.run`): one, and `retries` more at most. -/
def attempts {σ : Type} (cfg : RetryConfig) (run : Nat → σ → σ × AttemptResult) (surroundings : σ) :
    σ × List AttemptResult × Option AttemptResult :=
  cfg.attemptsFrom run (1 + cfg.retries.toNat) 0 surroundings

/-- The attempts of a task whose attempt `attempt` ended `asked` and whose answer came
(`RetryingRunner.run` given the attempt that goes on): that attempt goes on, `run` resuming its
session, and the fresh attempts after it are those `attempts` would have made after it. -/
def continued {σ : Type} (cfg : RetryConfig) (run : Nat → σ → σ × AttemptResult) (attempt : Nat)
    (surroundings : σ) : σ × List AttemptResult × Option AttemptResult :=
  cfg.attemptsFrom run (1 + cfg.retries.toNat - attempt) attempt surroundings

end RetryConfig

end Contraagent
