import Contraagent.Runs.Files.Ended

/-!
# A reader reads the rows that were appended whole

Of the rows a reader parses from a log's complete lines (`Log.rows`), in a format whose rows'
lines hold no newline (`RowFormat`):

- Every row a reader reads is a row an append was given (`Reachable.rows_given`): a line that
  a cut write left is the first bytes of a row, and parses as none. So is every row it reads
  once the run ended the log's cut line as it opened.
- A format of a type with two rows that differ writes no row as an empty line
  (`RowFormat.render_ne_nil`).
- Appends written whole to a log whose last line is ended add their rows after the rows it
  read, and leave the last line ended (`rows_append_whole`).
- Of a log whose last line is ended, an append of a row that may be cut, once the run ended the
  line it left (`Log.endLine`), adds the row when every byte of it reached the file, its newline
  perhaps not, and nothing else (`rows_cut_ended`).
- Of any log, an append of a row that may be cut, then the end of the line it left, reads the
  rows the log reads once its own last line is ended, and the row when every byte of the
  append but the last newline reached the file (`rows_append_endLine`). An append that is not
  cut reads the same rows with the row after them, the line with no end that the append ended
  first among them (`rows_append_whole_any`).
- A row that a reader reads is read after any appends, in its place (`rows_prefix`); and
  every byte of its line reached the file (`Reachable.rows_whole`).
-/

namespace Contraagent

namespace RowFormat

variable {Row : Type}

/-- No row is written as an empty line, of a type with two rows that differ: two rows that
differ are written as two lines, and a line that is the first bytes of a row's line, and not
all of it, is no row. -/
theorem parse_nil (format : RowFormat Row) {a b : Row} (differ : a ≠ b) : format.parse [] = none := by
  by_cases ea : format.render a = []
  · by_cases eb : format.render b = []
    · have pa := format.whole a
      have pb := format.whole b
      rw [ea] at pa
      rw [eb, pa] at pb
      exact absurd (Option.some.inj pb) differ
    · exact format.cut b [] List.nil_prefix fun same => eb same.symm
  · exact format.cut a [] List.nil_prefix fun same => ea same.symm

/-- A row's line holds a byte, of a type with two rows that differ. -/
theorem render_ne_nil (format : RowFormat Row) {a b : Row} (differ : a ≠ b) (row : Row) :
    format.render row ≠ [] := by
  intro empty
  have parsed := format.whole row
  rw [empty, format.parse_nil differ] at parsed
  cases parsed

theorem plain_each (format : RowFormat Row) (rows : List Row) :
    ∀ line ∈ rows.map format.render, newline ∉ line := by
  intro line held
  obtain ⟨row, _, rfl⟩ := List.mem_map.mp held
  exact format.plain row

end RowFormat

namespace Log

variable {Row : Type}

theorem rows_lines (format : RowFormat Row) (lines : List Line) (tail : Line) :
    ({ lines := lines, tail := tail } : Log).rows format = lines.filterMap format.parse := rfl

theorem filterMap_render (format : RowFormat Row) (rows : List Row) :
    (rows.map format.render).filterMap format.parse = rows := by
  induction rows with
  | nil => rfl
  | cons row rest ih => simp [format.whole, ih]

theorem filterMap_parse_render (format : RowFormat Row) (rows : List Row) :
    rows.filterMap (format.parse ∘ format.render) = rows := by
  rw [← List.filterMap_map]
  exact filterMap_render format rows

/-- Appends written whole to a log whose last line is ended add their rows after the rows it
read, and leave the last line ended. -/
theorem rows_append_whole (format : RowFormat Row) (log : Log) (ended : log.tail = []) (added : List Row) :
    (log.append (added.map format.render) (log.data (added.map format.render)).length).rows format
        = log.rows format ++ added
      ∧ (log.append (added.map format.render) (log.data (added.map format.render)).length).tail = [] := by
  by_cases none : added = []
  · subst none
    simp [append, ended]
  · have some : added.map format.render ≠ [] := by simpa using none
    rw [append_whole log _ (format.plain_each added) some _ (Nat.le_refl _)]
    simp [ended, rows, read, List.filterMap_append, filterMap_parse_render]

/-- Of a log whose last line is ended, an append of `row` that may be cut, once the run ended
the line it left: the rows the log read, and `row` when every byte of it reached the file, its
newline perhaps not. The first bytes of `row` alone are a line that is no row. -/
theorem rows_cut_ended (format : RowFormat Row) (log : Log) (ended : log.tail = []) (row : Row)
    (nonempty : format.render row ≠ []) (written : Nat) :
    ((log.append [format.render row] written).endLine).rows format
      = log.rows format ++ (if (format.render row).length ≤ written then [row] else []) := by
  have line := format.plain row
  have open_ : log.tail.isEmpty = true := by rw [ended]; rfl
  unfold Log.append Log.data
  simp only [List.isEmpty_cons, Bool.false_eq_true, ↓reduceIte, open_, List.nil_append, List.flatMap_cons,
    List.flatMap_nil, List.append_nil]
  by_cases all : (format.render row).length + 1 ≤ written
  · rw [List.take_of_length_le (by simp; omega), Log.write_row log _ line, ended, List.nil_append,
      Log.endLine_ended rfl]
    simp [rows, read, format.whole, show (format.render row).length ≤ written by omega]
  · have le : written ≤ (format.render row).length := by omega
    rw [List.take_append_of_le_length le, Log.write_plain log _ (Log.take_plain line written), ended,
      List.nil_append]
    have positive : 0 < (format.render row).length := List.length_pos_iff.mpr nonempty
    by_cases zero : written = 0
    · subst zero
      simp [Log.endLine, rows, read, show ¬ (format.render row).length ≤ 0 by omega]
    · have kept : ((format.render row).take written).isEmpty = false := by
        cases taken : (format.render row).take written with
        | nil =>
          have := congrArg List.length taken
          simp only [List.length_take, List.length_nil] at this
          omega
        | cons _ _ => rfl
      simp only [Log.endLine, kept, Bool.false_eq_true, ↓reduceIte, rows, read, List.filterMap_append]
      by_cases full : written = (format.render row).length
      · rw [full, List.take_length]
        simp [format.whole]
      · have cut := format.cut row ((format.render row).take written) (List.take_prefix _ _) fun same => by
          have := congrArg List.length same
          simp only [List.length_take] at this
          omega
        simp [cut, show ¬ (format.render row).length ≤ written by omega]

/-- Of any log, an append of `row` that may be cut, then the end of the line it left: the rows
the log reads once its own last line is ended, and `row` when every byte of the append but its
last newline reached the file. A log whose last line has no end gets a newline first, which
ends that line, so `row` is read only when the newline before it and every byte of it reached
the file. -/
theorem rows_append_endLine (format : RowFormat Row) (log : Log) (row : Row) (nonempty : format.render row ≠ [])
    (written : Nat) :
    ((log.append [format.render row] written).endLine).rows format
      = log.endLine.rows format ++ (if (log.data [format.render row]).length ≤ written + 1 then [row] else []) := by
  by_cases ended : log.tail = []
  · rw [rows_cut_ended format log ended row nonempty written, endLine_ended ended]
    have : (log.data [format.render row]).length = (format.render row).length + 1 := by
      simp [data, ended]
    rw [this]
    congr 2
    simp only [Nat.add_le_add_iff_right]
  · have open_ : log.tail.isEmpty = false := by
      cases is : log.tail.isEmpty with
      | false => rfl
      | true => exact absurd (List.isEmpty_iff.mp is) ended
    have size : (log.data [format.render row]).length = (format.render row).length + 2 := by
      simp [data, open_]
    rw [size]
    cases written with
    | zero =>
      have : ¬ (format.render row).length + 2 ≤ 0 + 1 := by omega
      simp only [this, ↓reduceIte, List.append_nil]
      unfold Log.append
      simp [write]
    | succ less =>
      have ends : log.write [newline] = log.endLine := by
        simp [write, push, endLine, open_]
      have step : log.append [format.render row] (less + 1) = log.endLine.append [format.render row] less := by
        unfold Log.append
        simp only [List.isEmpty_cons, Bool.false_eq_true, ↓reduceIte]
        rw [show log.data [format.render row] = newline :: log.endLine.data [format.render row] by
          simp [data, open_, endLine_tail]]
        rw [List.take_succ_cons, ← List.singleton_append, write_append, ends]
      rw [step, rows_cut_ended format log.endLine (endLine_tail log) row nonempty less]
      have same : ((format.render row).length ≤ less) = ((format.render row).length + 2 ≤ less + 1 + 1) := by
        apply propext
        omega
      simp only [same]

/-- An append that is not cut reads the rows the log reads once its last line is ended, and
the row after them; and leaves the last line ended. -/
theorem rows_append_whole_any (format : RowFormat Row) (log : Log) (row : Row) :
    (log.append [format.render row] (log.data [format.render row]).length).rows format
        = log.endLine.rows format ++ [row]
      ∧ (log.append [format.render row] (log.data [format.render row]).length).tail = [] := by
  have plain : ∀ line ∈ [format.render row], newline ∉ line := by simpa using format.plain_each [row]
  rw [append_whole log _ plain (by simp) _ (Nat.le_refl _)]
  refine ⟨?_, rfl⟩
  unfold endLine
  split
  · simp_all [rows, read, List.filterMap_append, format.whole]
  · show (_ ++ [log.tail] ++ [format.render row]).filterMap format.parse
      = (log.lines ++ [log.tail]).filterMap format.parse ++ [row]
    simp only [List.filterMap_append]
    simp [format.whole]

/-- A row that a reader reads is read after any append, in its place. -/
theorem rows_prefix (format : RowFormat Row) (log : Log) (lines : List Line)
    (plain : ∀ line ∈ lines, newline ∉ line) (written : Nat) :
    log.rows format <+: (log.append lines written).rows format := by
  obtain ⟨rest, is⟩ := append_keeps log lines plain written
  refine ⟨rest.filterMap format.parse, ?_⟩
  show log.lines.filterMap format.parse ++ _ = (log.append lines written).lines.filterMap format.parse
  rw [← is, List.filterMap_append]

/-- The rows a reader reads are read once the run ended the line with no end, in their place. -/
theorem rows_endLine_prefix (format : RowFormat Row) (log : Log) : log.rows format <+: log.endLine.rows format := by
  unfold endLine
  split
  · exact List.prefix_refl _
  · exact ⟨[log.tail].filterMap format.parse, by simp [rows, read, List.filterMap_append]⟩

/-- Every row a reader reads of a log that appends reached is a row an append was given, also
once the run ended the line with no end. -/
theorem Reachable.rows_given (format : RowFormat Row) {log : Log} {given : List Row}
    (reached : Reachable log (given.map format.render)) : ∀ row ∈ log.rows format, row ∈ given := by
  intro row mem
  obtain ⟨line, isRead, parses⟩ := List.mem_filterMap.mp mem
  obtain ⟨handed, has, starts⟩ := reached.read_given.1 line isRead
  obtain ⟨was, wasGiven, rfl⟩ := List.mem_map.mp has
  by_cases all : line = format.render was
  · rw [all, format.whole] at parses
    cases parses
    exact wasGiven
  · rw [format.cut was line starts all] at parses
    cases parses

/-- Every row a reader reads of a log that appends reached was written whole: its line, every
byte of it, is one of the complete lines. -/
theorem Reachable.rows_whole (format : RowFormat Row) {log : Log} {given : List Row}
    (reached : Reachable log (given.map format.render)) {row : Row} (mem : row ∈ log.rows format) :
    format.render row ∈ log.read := by
  obtain ⟨line, isRead, parses⟩ := List.mem_filterMap.mp mem
  obtain ⟨handed, has, starts⟩ := reached.read_given.1 line isRead
  obtain ⟨was, _, rfl⟩ := List.mem_map.mp has
  by_cases all : line = format.render was
  · rw [all, format.whole] at parses
    cases parses
    rw [← all]
    exact isRead
  · rw [format.cut was line starts all] at parses
    cases parses

end Log

/-- info: 'Contraagent.Log.Reachable.rows_given' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Log.Reachable.rows_given

/-- info: 'Contraagent.Log.rows_append_endLine' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Log.rows_append_endLine

end Contraagent
