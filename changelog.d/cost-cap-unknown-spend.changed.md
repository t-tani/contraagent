A launch under a cost cap (`max_budget_usd`, or one a spend cap gives it) ends `budget` the
moment its coding agent shows spend whose cost is not known: an omp subagent that runs on in the
background, an opencode step that ran a subagent whose calls the output does not show, a call
that reports no cost. A launch goes past its cost cap by at most one API call of its own model,
or one subagent it waits for. A route whose calls report a cost of 0, or a Claude Code model
that is not one of Claude's, is refused under a `max_budget_usd` too, not only under a spend cap.
