import Contraagent.Dispatch.Queue

/-!
# The run's grace window, and the tasks of a shield box

The queue makes the run's own time box from where the run's deadline counts from (`runBox`), and the
end of the run's grace window from it and the clock's reading as the invocation begins: `graceS`
after the later of the deadline and that reading (`hardStop`). A task is held to the deadline of
every box it is held to (`boxes`), the outermost first, and launches only before each of them
(`closedBy_none_iff`). A task created in a shield box is held to that box and to the boxes inside
it, and to the end of the run's grace window, not to the deadlines of the boxes outside it nor to the
run's (`shield_open_iff`); the innermost shield box comes first of them (`fromShield_shield`). From
the end of the grace window on, no task launches, whatever boxes it is in (`closed_bound`), so the
window bounds every clean-up of an invocation; an invocation that begins past the deadline has a
whole window from its start (`hardStop_after`).
-/

namespace Contraagent

/-- The end of the run's grace window is `graceS` after the run's deadline, or later, and `graceS`
after the invocation's start, or later. -/
theorem hardStop_after (countsFrom began : Time) (deadlineS graceS slackS : Duration) :
    (runBox countsFrom deadlineS slackS).deadlineAt + graceS ≤ hardStop countsFrom began deadlineS graceS
      ∧ began + graceS ≤ hardStop countsFrom began deadlineS graceS := by
  simp only [runBox, hardStop, Time, Duration] at *
  omega

/-- No box of some boxes keeps a task from launching exactly when the deadline of none of them has
passed. -/
theorem closedBy_none_iff (now : Time) (boxes : List TimeBox) :
    closedBy now boxes = none ↔ ∀ box ∈ boxes, now < box.deadlineAt := by
  induction boxes with
  | nil => simp [closedBy]
  | cons box rest ih =>
    simp only [closedBy, List.mem_cons, forall_eq_or_imp]
    by_cases passed : now ≥ box.deadlineAt
    · simp only [passed, ite_true, reduceCtorEq, false_iff, not_and]
      intro before
      exact absurd passed (Int.not_le.mpr before)
    · simp only [passed, ite_false, ih]
      constructor
      · intro rest_ok; exact ⟨Int.not_le.mp passed, rest_ok⟩
      · intro h; exact h.2

/-- Of boxes one of which is a shield box, those from the innermost shield box on begin with it: a
shield box, with no shield box inside it. -/
theorem fromShield_shield {boxes : List TimeBox} (some_ : boxes.any (·.shield) = true) :
    ∃ box inside, fromShield boxes = box :: inside ∧ box.shield = true ∧ inside.any (·.shield) = false := by
  induction boxes with
  | nil => simp at some_
  | cons box rest ih =>
    unfold fromShield
    by_cases deeper : rest.any (·.shield) = true
    · simp only [deeper, ite_true]
      exact ih deeper
    · have none_ : rest.any (·.shield) = false := by simpa using deeper
      simp only [none_, Bool.false_eq_true, ite_false]
      have own : box.shield = true := by
        simp only [List.any_cons, none_, Bool.or_false] at some_
        exact some_
      exact ⟨box, rest, rfl, own, none_⟩

/-- A task of a shield box launches exactly before the end of the run's grace window and before the
deadlines of its innermost shield box and the boxes inside it: the deadlines of the boxes outside it,
the run's included, do not keep it from launching. -/
theorem shield_open_iff {cfg : QueueConfig} {stop : Time} (graced : cfg.hardStopAt = some stop) {task : Task}
    (shield : shielded task = true) (now : Time) :
    closed cfg now task = none ↔ now < stop ∧ ∀ box ∈ fromShield task.timeBoxes, now < box.deadlineAt := by
  unfold closed
  rw [graced]
  have held : boxes cfg task = fromShield task.timeBoxes := by simp [boxes, shield]
  by_cases over : now ≥ stop
  · simp only [shield, over, and_self, ite_true, reduceCtorEq, false_iff, not_and]
    intro early
    exact absurd over (Int.not_le.mpr early)
  · simp only [shield, over, and_false, ite_false, held, closedBy_none_iff]
    constructor
    · intro open_; exact ⟨Int.not_le.mp over, open_⟩
    · intro h; exact h.2

/-- A task that is no task of a shield box launches exactly before the deadlines of the run's box and
of every box its flow calls entered. -/
theorem unshielded_open_iff {cfg : QueueConfig} {task : Task} (plain : shielded task = false) (now : Time) :
    closed cfg now task = none ↔ ∀ box ∈ cfg.timeBox.toList ++ task.timeBoxes, now < box.deadlineAt := by
  have held : boxes cfg task = cfg.timeBox.toList ++ task.timeBoxes := by simp [boxes, plain]
  unfold closed
  cases cfg.hardStopAt with
  | none => simp only [held, closedBy_none_iff]
  | some stop => simp only [plain, Bool.false_eq_true, false_and, ite_false, held, closedBy_none_iff]

/-- From the end of the run's grace window on, no task launches, whatever time boxes it is in: a task
of a shield box no longer launches then, and any other is held to the run's deadline, which comes no
later. -/
theorem closed_bound {cfg : QueueConfig} {run : TimeBox} (made : cfg.timeBox = some run) {stop : Time}
    (graced : cfg.hardStopAt = some stop) (after : run.deadlineAt ≤ stop) (task : Task) {now : Time}
    (past : stop ≤ now) : (closed cfg now task).isSome = true := by
  cases shield : shielded task with
  | true =>
    unfold closed
    rw [graced]
    simp only [shield, true_and, ge_iff_le, past, ite_true, Option.isSome_some]
  | false =>
    cases opens : closed cfg now task with
    | some _ => rfl
    | none =>
      have early := ((unshielded_open_iff shield now).mp opens) run (by simp [made])
      exact absurd (Int.lt_of_lt_of_le early (Int.le_trans after past)) (Int.lt_irrefl now)

/-- info: 'Contraagent.closed_bound' depends on axioms: [propext, Quot.sound] -/
#guard_msgs in
#print axioms closed_bound

/-- info: 'Contraagent.shield_open_iff' depends on axioms: [propext, Quot.sound] -/
#guard_msgs in
#print axioms shield_open_iff

end Contraagent
