A launch round on a metered credential whose coding agent reported no cost has an unknown cost,
not a cost of 0: a Claude Code launch killed before its `result`, a crash that reports 0, a model
that Claude Code cannot price (`costBasis: unknown`), an opencode, pi or omp call that reports a cost
of 0 for tokens it used or `tokensMissing`, a subagent whose spend the coding agent's output does not
show, and every Codex and agy launch on a key. A round on a flat-rate login costs 0. A spend cap charges such a round the cost cap it ran under and the run spend cap
its reservation; a killed Claude Code launch was charged 0. Its `charged` row in `spend.jsonl` says
`"unknown": true`, as do the rows a resume writes for the launches an earlier invocation's end cut.
A launch that started no process (the run is stopping, its task was cancelled, or its command
could not start) is no such round: its result reports a cost of 0, and the spend caps charge it
nothing.
A total over rounds, hops, attempts, tasks or a run holds the costs reported in `cost_usd` and
counts the rounds that reported none in a new `cost_unknown` (`LaunchResult`, `Hop`, journal and
launch rows, `RunReport.summary`, the monitor's `RunSummary`, `ModelUsage`, `TrendTotals`,
`TrendKind` and `TrendRun`); with any, `cost_usd` is a lower bound. The monitor shows such a cost as
"not reported", or the known part with the number of rounds not reported. A launch's cost holds its
subagents': Claude Code's result and omp's `task` results hold them, opencode's child sessions
and omp's subagents in the background make the cost not known, and the transcripts of agy's
subagents and the rollout files of Codex's child threads add their tokens. A
backend's reader says that a launch's cost is not known with `EventFold.add_cost(None)`.
