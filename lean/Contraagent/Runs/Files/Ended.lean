import Contraagent.Runs.Files.Whole

/-!
# A run reads, as it opens, what every later read reads

A write that was cut may leave a log's last line with no newline. A run ends that line as it
opens, before it reads the log (`endLine`, `end_line`). Of the description of a run's logs,
for rows that hold no newline:

- After it, the log has no line with no end (`endLine_tail`). It reads the lines it read
  before, and the line that had no end, as one more (`endLine_read`).
- What the run reads then stays the first lines of every later read, after any appends, cut
  or not (`endLine_appends`).
- Appends written whole add their rows after those lines, and nothing else
  (`endLine_appends_whole`): a count of the lines read as the run opened, and one more for each
  row it appended whole, is the count of the lines a later read reads. Left to the next
  append, the line with no end would become a line only then, after the lines counted.
-/

namespace Contraagent

namespace Log

theorem endLine_tail (log : Log) : log.endLine.tail = [] := by
  unfold endLine
  split
  · exact List.isEmpty_iff.mp ‹_›
  · rfl

theorem endLine_read (log : Log) :
    log.endLine.read = log.read ++ (if log.tail.isEmpty then [] else [log.tail]) := by
  unfold endLine
  split <;> simp_all [read]

/-- A log whose last line is ended is left as it is. -/
theorem endLine_ended {log : Log} (ended : log.tail = []) : log.endLine = log := by
  simp [endLine, ended]

/-- A line that is read is read after any appends that follow, in its place. -/
theorem appends_prefix (log : Log) (steps : List (List Line × Nat))
    (plain : ∀ step ∈ steps, ∀ row ∈ step.1, newline ∉ row) : log.read <+: (log.appends steps).read := by
  induction steps generalizing log with
  | nil => exact List.prefix_refl _
  | cons step rest ih =>
    exact (append_keeps log step.1 (plain step List.mem_cons_self) step.2).trans
      (ih (log.append step.1 step.2) fun other at_ => plain other (List.mem_cons_of_mem _ at_))

/-- What a run reads of a log as it opens stays the first lines of every later read, after any
appends, cut or not. -/
theorem endLine_appends (log : Log) (steps : List (List Line × Nat))
    (plain : ∀ step ∈ steps, ∀ row ∈ step.1, newline ∉ row) :
    log.endLine.read <+: (log.endLine.appends steps).read :=
  appends_prefix log.endLine steps plain

/-- Appends written whole to a log whose last line is ended add their rows as lines, and leave
the last line ended. -/
theorem appends_whole (log : Log) (ended : log.tail = []) (steps : List (List Line × Nat))
    (plain : ∀ step ∈ steps, ∀ row ∈ step.1, newline ∉ row)
    (whole : ∀ step ∈ steps, (step.1.flatMap (· ++ [newline])).length ≤ step.2) :
    log.appends steps = { lines := log.lines ++ steps.flatMap (·.1), tail := [] } := by
  induction steps generalizing log with
  | nil =>
    cases log
    simp_all [appends]
  | cons step rest ih =>
    show (log.append step.1 step.2).appends rest = _
    have appended : log.append step.1 step.2 = { lines := log.lines ++ step.1, tail := [] } := by
      by_cases none : step.1 = []
      · rw [none]
        cases log
        simp_all [append]
      · have data : (log.data step.1).length ≤ step.2 := by
          simpa [data, ended] using whole step List.mem_cons_self
        rw [append_whole log step.1 (plain step List.mem_cons_self) none step.2 data]
        simp [ended]
    rw [appended, ih _ rfl (fun other at_ => plain other (List.mem_cons_of_mem _ at_))
      (fun other at_ => whole other (List.mem_cons_of_mem _ at_))]
    simp

/-- After a run ended a log's cut line as it opened, appends written whole add their rows after
the lines it read then, and nothing else. -/
theorem endLine_appends_whole (log : Log) (steps : List (List Line × Nat))
    (plain : ∀ step ∈ steps, ∀ row ∈ step.1, newline ∉ row)
    (whole : ∀ step ∈ steps, (step.1.flatMap (· ++ [newline])).length ≤ step.2) :
    (log.endLine.appends steps).read = log.endLine.read ++ steps.flatMap (·.1) := by
  rw [appends_whole log.endLine (endLine_tail log) steps plain whole]
  rfl

end Log

/-- info: 'Contraagent.Log.endLine_appends' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Log.endLine_appends

/-- info: 'Contraagent.Log.endLine_appends_whole' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Log.endLine_appends_whole

end Contraagent
