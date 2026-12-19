import Contraagent.Dispatch.Queue

/-!
# Which box a deferral names, and the box that catches it

The queue defers a task past a deadline in the name of the outermost box, of those the task is held
to, whose deadline passed (`closedBy_names`): a box whose deadline the deadline of a box around it
capped is not named while that one has passed too. A box catches a deferral exactly when the
deferral names it (`TimeBox.catches`), which ends the box's block with no exception; every other
deferral passes the box: one by another box (`catches_named`), and one that names no box, by
the run's deadline or its grace window, for a resting credential or for the run spend cap
(`catches_unnamed`). So the box that deferred a task, and only that box, catches its deferral
(`closed_caught`).
-/

namespace Contraagent

/-- A box catches only a deferral that names it. -/
theorem catches_named {box : TimeBox} {cause : DeferralCause} (caught : box.catches cause = true) :
    ∃ name, box.name = some name ∧ cause.timeBox = some name := by
  unfold TimeBox.catches at caught
  cases named : box.name with
  | none => simp [named] at caught
  | some name =>
    simp only [named, Option.isSome_some, Bool.true_and, beq_iff_eq] at caught
    exact ⟨name, rfl, caught⟩

/-- A deferral that names no box passes every box. -/
theorem catches_unnamed (box : TimeBox) {cause : DeferralCause} (unnamed : cause.timeBox = none) :
    box.catches cause = false := by
  cases caught : box.catches cause with
  | false => rfl
  | true =>
    obtain ⟨_, _, names⟩ := catches_named caught
    rw [unnamed] at names
    cases names

/-- A box of flow code catches a deferral that names it. -/
theorem catches_own {box : TimeBox} {name : String} (named : box.name = some name) {cause : DeferralCause}
    (names : cause.timeBox = some name) : box.catches cause = true := by
  simp [TimeBox.catches, named, names]

/-- A deferral past a deadline names the first box, of some boxes, outermost first, whose deadline
passed: the deadline of each box before it has not passed. -/
theorem closedBy_names {now : Time} {boxes : List TimeBox} {why : Deferral} (closes : closedBy now boxes = some why) :
    ∃ outer box inner, boxes = outer ++ box :: inner ∧ (∀ b ∈ outer, now < b.deadlineAt) ∧ box.deadlineAt ≤ now
      ∧ why = { cause := { cause := "deadline", timeBox := box.name } } := by
  induction boxes with
  | nil => simp [closedBy] at closes
  | cons first rest ih =>
    unfold closedBy at closes
    by_cases passed : now ≥ first.deadlineAt
    · simp only [passed, ite_true, Option.some.injEq] at closes
      exact ⟨[], first, rest, rfl, by simp, passed, closes.symm⟩
    · simp only [passed, ite_false] at closes
      obtain ⟨outer, box, inner, split_, before, at_, is⟩ := ih closes
      refine ⟨first :: outer, box, inner, by simp [split_], ?_, at_, is⟩
      intro b mem
      simp only [List.mem_cons] at mem
      rcases mem with rfl | mem
      · exact Int.not_le.mp passed
      · exact before b mem

/-- A deferral past the deadline of one of some boxes names the outermost of them whose deadline
passed, which catches it; a box named otherwise passes it. -/
theorem closedBy_caught {now : Time} {boxes : List TimeBox} {why : Deferral} (closes : closedBy now boxes = some why) :
    ∃ outer box inner, boxes = outer ++ box :: inner ∧ (∀ b ∈ outer, now < b.deadlineAt) ∧ box.deadlineAt ≤ now
      ∧ why.cause.timeBox = box.name ∧ ∀ other : TimeBox, other.catches why.cause = true → other.name = box.name := by
  obtain ⟨outer, box, inner, split_, before, at_, is⟩ := closedBy_names closes
  subst is
  refine ⟨outer, box, inner, split_, before, at_, rfl, ?_⟩
  intro other caught
  obtain ⟨name, own, names⟩ := catches_named caught
  rw [own]
  exact names.symm

/-- The box that deferred a task, and only it, catches the deferral. A task the queue keeps from
launching is kept so by the run's grace window, a deferral that names no box and that every box
passes; or past the deadline of a box it is held to (`boxes`), the outermost whose deadline passed,
in whose name the queue defers it: that box catches the deferral, and a box named otherwise
passes it. -/
theorem closed_caught {cfg : QueueConfig} {now : Time} {task : Task} {why : Deferral}
    (closes : closed cfg now task = some why) :
    (why.cause.timeBox = none ∧ ∀ box : TimeBox, box.catches why.cause = false)
      ∨ ∃ outer box inner, boxes cfg task = outer ++ box :: inner ∧ (∀ b ∈ outer, now < b.deadlineAt)
          ∧ box.deadlineAt ≤ now ∧ why.cause.timeBox = box.name
          ∧ (∀ other : TimeBox, other.catches why.cause = true → other.name = box.name) := by
  unfold closed at closes
  cases graced : cfg.hardStopAt with
  | none => rw [graced] at closes; exact Or.inr (closedBy_caught closes)
  | some stop =>
    rw [graced] at closes
    by_cases over : shielded task = true ∧ now ≥ stop
    · simp only [over, and_self, ite_true, Option.some.injEq] at closes
      subst closes
      exact Or.inl ⟨rfl, fun box => catches_unnamed box rfl⟩
    · simp only [over, ite_false] at closes
      exact Or.inr (closedBy_caught closes)

/-- info: 'Contraagent.closed_caught' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms closed_caught

end Contraagent
