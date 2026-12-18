import Contraagent.Dispatch.Queue

/-!
# The run's grace window, from the later of its deadline and the invocation's start

The queue makes the run's own time box from where the run's deadline counts from and the clock's
reading as the invocation begins (`runBox`). Its grace window ends `graceS` after the later of the
deadline and that reading (`runBox_graceEnd`). Until then the run's deadline keeps no task of one of
its finishing kinds from launching (`runBox_finishing_open`, `closed_finishing_open`): an invocation
that begins past the deadline, as a resume of a run whose deadline counts from an earlier start, still
launches the tasks that do its clean-up, for a whole grace window. From then on the run's deadline
lets no task launch (`runBox_bound`, `closed_bound`), so the window bounds what an invocation launches.
-/

namespace Contraagent

/-- The run's grace window ends `graceS` after the later of its deadline and the invocation's start. -/
theorem runBox_graceEnd (countsFrom began : Time) (deadlineS graceS slackS : Duration) (kinds : List Kind) :
    (runBox countsFrom began deadlineS graceS slackS kinds).deadlineAt
        + (runBox countsFrom began deadlineS graceS slackS kinds).graceS
      = max (countsFrom + deadlineS) began + graceS := by
  simp only [runBox, Time, Duration] at *
  omega

/-- Before its grace window ends, the run's time box keeps no task of one of its finishing kinds from
launching. -/
theorem runBox_finishing_open {countsFrom began : Time} {deadlineS graceS slackS : Duration} {kinds : List Kind}
    {task : Task} (finishing : kinds.contains task.kind = true) {now : Time}
    (within : now < max (countsFrom + deadlineS) began + graceS) :
    closedBy now task [runBox countsFrom began deadlineS graceS slackS kinds] = none := by
  have still : ¬ now ≥ (runBox countsFrom began deadlineS graceS slackS kinds).deadlineAt
      + (runBox countsFrom began deadlineS graceS slackS kinds).graceS := by
    rw [runBox_graceEnd]; simp only [Time, Duration] at *; omega
  have kind : (runBox countsFrom began deadlineS graceS slackS kinds).finishingKinds.contains task.kind = true := finishing
  simp only [closedBy, still, ite_false, kind, not_true, and_false]

/-- From the end of its grace window on, the run's time box lets no task launch. -/
theorem runBox_bound {countsFrom began : Time} {deadlineS graceS slackS : Duration} {kinds : List Kind}
    (task : Task) {now : Time} (past : max (countsFrom + deadlineS) began + graceS ≤ now) :
    closedBy now task [runBox countsFrom began deadlineS graceS slackS kinds]
      = some { cause := { cause := "grace_window", flowCall := none } } := by
  have over : now ≥ (runBox countsFrom began deadlineS graceS slackS kinds).deadlineAt
      + (runBox countsFrom began deadlineS graceS slackS kinds).graceS := by
    rw [runBox_graceEnd]; simp only [Time, Duration] at *; omega
  simp only [closedBy, over, ite_true]
  rfl

/-- A box that keeps a task from launching keeps it so behind any boxes before it. -/
theorem closedBy_append_isSome (now : Time) (task : Task) (before : List TimeBox) {after : List TimeBox}
    (stops : (closedBy now task after).isSome = true) : (closedBy now task (before ++ after)).isSome = true := by
  induction before with
  | nil => exact stops
  | cons box rest ih =>
    simp only [List.cons_append, closedBy]
    split
    · rfl
    · split
      · rfl
      · exact ih

/-- A task of one of the run's finishing kinds, in no time box of a flow call, is not kept from
launching by any box before the run's grace window ends. -/
theorem closed_finishing_open {cfg : QueueConfig} {countsFrom began : Time} {deadlineS graceS slackS : Duration}
    {kinds : List Kind} (made : cfg.timeBox = some (runBox countsFrom began deadlineS graceS slackS kinds))
    {task : Task} (alone : task.timeBoxes = []) (finishing : kinds.contains task.kind = true) {now : Time}
    (within : now < max (countsFrom + deadlineS) began + graceS) : closed cfg now task = none := by
  unfold closed boxes
  rw [alone, made]
  exact runBox_finishing_open finishing within

/-- From the end of the run's grace window on, no task launches, whatever time boxes it is in. -/
theorem closed_bound {cfg : QueueConfig} {countsFrom began : Time} {deadlineS graceS slackS : Duration}
    {kinds : List Kind} (made : cfg.timeBox = some (runBox countsFrom began deadlineS graceS slackS kinds))
    (task : Task) {now : Time} (past : max (countsFrom + deadlineS) began + graceS ≤ now) :
    (closed cfg now task).isSome = true := by
  unfold closed boxes
  rw [made]
  apply closedBy_append_isSome
  show (closedBy now task [runBox countsFrom began deadlineS graceS slackS kinds]).isSome = true
  rw [runBox_bound task past]
  rfl

/-- info: 'Contraagent.closed_bound' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms closed_bound

/-- info: 'Contraagent.closed_finishing_open' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms closed_finishing_open

end Contraagent
