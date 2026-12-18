import Contraagent.Execution.Run

/-!
# Where the run's deadline counts from, over resumes and a chain of runs

A run's starts are written by each run start (`RunStarts.opened`): its first, a resume of it, or the
first start of a run that resumes from another. `RunStarts.Chained t s` says that `s` are the starts
of a run of a chain of runs whose first run first started at `t`: the first run, a resume of a run
of the chain, or a run that resumes from one. `RunStarts.Own t s` says that `s` are the starts of a
run that first started at `t`, through any number of its resumes, whatever run it resumes from.

Counted from the chain start (`chainStart`), every run of a chain counts its deadline from the first
start of the chain's first run, through every resume and every run that resumes from another
(`Chained.chainStart`). Counted from the first start (`firstStart`), each run counts from its own first
start, through every resume of it, and a run that resumes from another has a deadline of its own
(`Own.firstStart`). Counted from the start (`start`), each invocation counts from its own start
(`countsFrom_start`).
-/

namespace Contraagent

namespace RunStarts

/-- The starts of a run of a chain of runs whose first run first started at `t`. -/
inductive Chained : Time → RunStarts → Prop
  | first (now : Time) : Chained now (opened none none now)
  | resume {t : Time} {s : RunStarts} (earlier : Option RunStarts) (now : Time) :
      Chained t s → Chained t (opened (some s) earlier now)
  | resumeFrom {t : Time} {e : RunStarts} (now : Time) : Chained t e → Chained t (opened none (some e) now)

/-- The starts of a run that first started at `t`, through its resumes. -/
inductive Own : Time → RunStarts → Prop
  | began (earlier : Option RunStarts) (now : Time) : Own now (opened none earlier now)
  | resume {t : Time} {s : RunStarts} (earlier : Option RunStarts) (now : Time) :
      Own t s → Own t (opened (some s) earlier now)

/-- Every run of a chain of runs counts its deadline, counted from the chain start, from the first
start of the chain's first run. -/
theorem Chained.chainStart {t : Time} {s : RunStarts} (h : Chained t s) : s.countsFrom .chainStart = t := by
  induction h with
  | first => rfl
  | resume _ _ _ ih => exact ih
  | resumeFrom _ _ ih => exact ih

/-- A run counts its deadline, counted from the first start, from its own first start, through every
resume of it, whatever run it resumes from. -/
theorem Own.firstStart {t : Time} {s : RunStarts} (h : Own t s) : s.countsFrom .firstStart = t := by
  induction h with
  | began earlier => cases earlier <;> rfl
  | resume _ _ _ ih => exact ih

/-- Every run start counts the deadline, counted from the start, from its own start. -/
theorem countsFrom_start (previous earlier : Option RunStarts) (now : Time) :
    (opened previous earlier now).countsFrom .start = now := by
  cases previous <;> cases earlier <;> rfl

/-- A run that resumes from another first starts as it begins, so its deadline counted from the
first start is a deadline of its own, while counted from the chain start it is the earlier run's. -/
theorem opened_resumeFrom (e : RunStarts) (now : Time) :
    (opened none (some e) now).countsFrom .firstStart = now
      ∧ (opened none (some e) now).countsFrom .chainStart = e.countsFrom .chainStart :=
  ⟨rfl, rfl⟩

end RunStarts

/-- info: 'Contraagent.RunStarts.Chained.chainStart' does not depend on any axioms -/
#guard_msgs in
#print axioms RunStarts.Chained.chainStart

/-- info: 'Contraagent.RunStarts.Own.firstStart' does not depend on any axioms -/
#guard_msgs in
#print axioms RunStarts.Own.firstStart

end Contraagent
