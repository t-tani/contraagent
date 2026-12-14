import Contraagent.Runs.Emitted

/-!
# The rows of each life are numbered in the order they were emitted

Of the description of a task's emitted rows, in every log they reach (`Reachable`): from no
log, by any begins, emits and finishes, in any order, so also by the tool calls of one
launch that run at once. Each takes its turn under the lock.

The numbers that the emitted rows of a life hold, in the order of the log, are 0, 1, …,
n − 1, n the rows of the life (`Reachable.seq_numbered`). An emit that is not refused
answers the number of rows its life held, and writes its row with that number as the next
row of that life (`emit_number`). Every change appends to the log (`Later.extends`), so a
reader of any life reads, in every later log, the rows it read before, with any new ones
after them (`Later.rows_prefix`): the row an emit numbers `n` is the `n`th row of its life in
every later log (`Later.numbered`), and of two emits into one life the later answers the
greater number (`Later.numbers_increase`). A life holds at most the rows its cap allows when
every emit into it passed that cap (`Reachable.capped`).
-/

namespace Contraagent.Emitted

/-! ## Reading a log that grows -/

@[simp] theorem lives_append (a b : List EmittedRow) : lives (a ++ b) = lives a + lives b := by
  induction a with
  | nil => simp [lives]
  | cons row rest ih => cases row <;> simp [lives, ih] <;> omega

@[simp] theorem lifeAfter_append (current : Option Nat) (a b : List EmittedRow) :
    lifeAfter current (a ++ b) = lifeAfter (lifeAfter current a) b := by
  induction a generalizing current with
  | nil => rfl
  | cons row rest ih => cases row <;> simp [lifeAfter, ih]

@[simp] theorem rowsOf_append (life : Nat) (a b : List EmittedRow) :
    rowsOf life (a ++ b) = rowsOf life a ++ rowsOf life b := by
  induction a with
  | nil => simp [rowsOf]
  | cons row rest ih => cases row <;> simp [rowsOf, ih]

@[simp] theorem endsOf_append (life : Nat) (a b : List EmittedRow) :
    endsOf life (a ++ b) = endsOf life a ++ endsOf life b := by
  induction a with
  | nil => simp [endsOf]
  | cons row rest ih => cases row <;> simp [endsOf, ih]

@[simp] theorem currentLife_began (log : List EmittedRow) (life : Nat) :
    currentLife (log ++ [.began life]) = some life := by
  simp [currentLife, lifeAfter]

@[simp] theorem currentLife_emitted (log : List EmittedRow) (life seq attempt : Nat) (session : String) :
    currentLife (log ++ [.emitted life seq attempt session]) = currentLife log := by
  simp [currentLife, lifeAfter]

@[simp] theorem currentLife_ended (log : List EmittedRow) (life count : Nat) :
    currentLife (log ++ [.ended life count]) = currentLife log := by
  simp [currentLife, lifeAfter]

/-- The current life is one that a `began` row of the log names, or the one before it. -/
theorem lifeAfter_some (rows : List EmittedRow) :
    ∀ current life, lifeAfter current rows = some life → current = some life ∨ EmittedRow.began life ∈ rows := by
  induction rows with
  | nil => intro current life is; exact Or.inl is
  | cons row rest ih =>
    intro current life is
    cases row with
    | began l =>
      rcases ih (some l) life is with same | later
      · exact Or.inr (by simp at same; simp [same])
      · exact Or.inr (List.mem_cons_of_mem _ later)
    | emitted =>
      rcases ih current life is with same | later
      · exact Or.inl same
      · exact Or.inr (List.mem_cons_of_mem _ later)
    | ended =>
      rcases ih current life is with same | later
      · exact Or.inl same
      · exact Or.inr (List.mem_cons_of_mem _ later)

/-! ## Each change -/

/-- An emit changes nothing, or writes its row into a current life that is not complete and
has room for it, numbered by the rows that life held, and answers that number. -/
theorem emit_log (maxEmitted : Option Nat) (attempt : Nat) (session : String) (log : List EmittedRow) :
    (emit maxEmitted attempt session log).1 = log
      ∨ ∃ life, currentLife log = some life ∧ complete life log = false
          ∧ room maxEmitted (rowsOf life log).length = true
          ∧ emit maxEmitted attempt session log
              = (log ++ [.emitted life (rowsOf life log).length attempt session], .ok (rowsOf life log).length) := by
  unfold emit
  cases current : currentLife log with
  | none => exact Or.inl rfl
  | some life =>
    by_cases ended : complete life log = true
    · exact Or.inl (by simp [ended])
    · by_cases fits : room maxEmitted (rowsOf life log).length = true
      · exact Or.inr ⟨life, rfl, by simpa using ended, fits, by simp [ended, fits]⟩
      · exact Or.inl (by simp [ended, fits])

/-- A finish changes nothing, or ends a current life that is not complete with the number of
rows it holds. -/
theorem finish_log (log : List EmittedRow) :
    finish log = log
      ∨ ∃ life, currentLife log = some life ∧ complete life log = false
          ∧ finish log = log ++ [.ended life (rowsOf life log).length] := by
  unfold finish
  cases current : currentLife log with
  | none => exact Or.inl rfl
  | some life =>
    by_cases ended : complete life log = true
    · exact Or.inl (by simp [ended])
    · exact Or.inr ⟨life, rfl, by simpa using ended, by simp [ended]⟩

/-- An emit that is not refused writes its row into a current life that is not complete and
has room for it, numbered by the rows that life held, and answers that number. -/
theorem emit_answered (maxEmitted : Option Nat) (attempt : Nat) (session : String) (log : List EmittedRow)
    (n : Nat) (answered : (emit maxEmitted attempt session log).2 = .ok n) :
    ∃ life, currentLife log = some life ∧ complete life log = false
      ∧ room maxEmitted (rowsOf life log).length = true
      ∧ emit maxEmitted attempt session log
          = (log ++ [.emitted life (rowsOf life log).length attempt session], .ok (rowsOf life log).length) := by
  unfold emit at answered ⊢
  cases current : currentLife log with
  | none => simp [current] at answered
  | some life =>
    simp only [current] at answered ⊢
    by_cases ended : complete life log = true
    · simp [ended] at answered
    · by_cases fits : room maxEmitted (rowsOf life log).length = true
      · exact ⟨life, rfl, by simpa using ended, fits, by simp [ended, fits]⟩
      · simp [ended, fits] at answered

/-- An emit that is not refused answers the number of rows its life held, and its row, with
that number, is the next row of that life, whatever its attempt and its session: the rows
of one life continue across correction rounds, hops and attempts. -/
theorem emit_number (maxEmitted : Option Nat) (attempt : Nat) (session : String) (log : List EmittedRow)
    (n : Nat) (answered : (emit maxEmitted attempt session log).2 = .ok n) :
    ∃ life, currentLife log = some life ∧ n = (rowsOf life log).length
      ∧ rowsOf life (emit maxEmitted attempt session log).1 = rowsOf life log ++ [(n, attempt, session)] := by
  obtain ⟨life, current, _, _, is⟩ := emit_answered maxEmitted attempt session log n answered
  rw [is] at answered ⊢
  cases answered
  exact ⟨life, current, rfl, by simp [rowsOf]⟩

/-- No emit is made into a life that is complete. -/
theorem emit_complete (maxEmitted : Option Nat) (attempt : Nat) (session : String) (log : List EmittedRow)
    (life : Nat) (current : currentLife log = some life) (done : complete life log = true) :
    emit maxEmitted attempt session log = (log, .error .ended) := by
  simp [emit, current, done]

/-- No emit is made before a life began. -/
theorem emit_notBegun (maxEmitted : Option Nat) (attempt : Nat) (session : String) (log : List EmittedRow)
    (none_ : currentLife log = none) :
    emit maxEmitted attempt session log = (log, .error .notBegun) := by
  simp [emit, none_]

/-- No emit is made into a life that holds as many rows as its cap allows. -/
theorem emit_full (cap : Nat) (attempt : Nat) (session : String) (log : List EmittedRow) (life : Nat)
    (current : currentLife log = some life) (running : complete life log = false)
    (held : cap ≤ (rowsOf life log).length) :
    emit (some cap) attempt session log = (log, .error .full) := by
  have : ¬ (rowsOf life log).length < cap := by omega
  simp [emit, current, running, room, this]

/-- Each change leaves the log as it was or appends one row to it. -/
def Grows (log next : List EmittedRow) : Prop :=
  next = log ∨ ∃ row, next = log ++ [row]

theorem begin_grows (log : List EmittedRow) : Grows log (begin log).1 :=
  Or.inr ⟨.began (lives log), rfl⟩

theorem emit_grows (maxEmitted : Option Nat) (attempt : Nat) (session : String) (log : List EmittedRow) :
    Grows log (emit maxEmitted attempt session log).1 := by
  rcases emit_log maxEmitted attempt session log with same | ⟨life, _, _, _, is⟩
  · exact Or.inl same
  · exact Or.inr ⟨.emitted life (rowsOf life log).length attempt session, by rw [is]⟩

theorem finish_grows (log : List EmittedRow) : Grows log (finish log) := by
  rcases finish_log log with same | ⟨life, _, _, is⟩
  · exact Or.inl same
  · exact Or.inr ⟨.ended life (rowsOf life log).length, is⟩

theorem Grows.extends {log next : List EmittedRow} (h : Grows log next) : ∃ extra, next = log ++ extra := by
  rcases h with same | ⟨row, is⟩
  · exact ⟨[], by simp [same]⟩
  · exact ⟨[row], is⟩

/-- A log that grows by one row keeps its first `k` rows, or holds no more than `k`. -/
theorem Grows.take {log next : List EmittedRow} (h : Grows log next) (k : Nat) :
    next.take k = log.take k ∨ next.take k = next := by
  rcases h with same | ⟨row, is⟩
  · exact Or.inl (by rw [same])
  · by_cases within : k ≤ log.length
    · exact Or.inl (by rw [is, List.take_append_of_le_length within])
    · exact Or.inr (List.take_of_length_le (by rw [is]; simp; omega))

/-! ## Every log reached -/

/-- The logs reached from `log`: by any begins, emits and finishes, in any order. An emit
passes the cap of the life it is made in (`capOf`, the `max_emitted` of the task's kind in
the invocation of the run that began the life); every theorem holds for every `capOf`. -/
inductive Later (capOf : Nat → Option Nat) (log : List EmittedRow) : List EmittedRow → Prop
  | now : Later capOf log log
  | begin {later : List EmittedRow} : Later capOf log later → Later capOf log (Emitted.begin later).1
  | emit {later : List EmittedRow} (attempt : Nat) (session : String) :
      Later capOf log later → Later capOf log (Emitted.emit ((currentLife later).bind capOf) attempt session later).1
  | finish {later : List EmittedRow} : Later capOf log later → Later capOf log (Emitted.finish later)

/-- The logs a task's emitted rows reach: from no log, by any begins, emits and finishes. -/
abbrev Reachable (capOf : Nat → Option Nat) (log : List EmittedRow) : Prop :=
  Later capOf [] log

/-- Every change appends: a later log holds the earlier one as its first rows. -/
theorem Later.extends {capOf : Nat → Option Nat} {log later : List EmittedRow} (h : Later capOf log later) :
    ∃ extra, later = log ++ extra := by
  induction h with
  | now => exact ⟨[], by simp⟩
  | begin _ ih =>
    obtain ⟨extra, is⟩ := ih
    obtain ⟨more, grown⟩ := (begin_grows _).extends
    exact ⟨extra ++ more, by rw [grown, is, List.append_assoc]⟩
  | emit attempt session _ ih =>
    obtain ⟨extra, is⟩ := ih
    obtain ⟨more, grown⟩ := (emit_grows _ attempt session _).extends
    exact ⟨extra ++ more, by rw [grown, is, List.append_assoc]⟩
  | finish _ ih =>
    obtain ⟨extra, is⟩ := ih
    obtain ⟨more, grown⟩ := (finish_grows _).extends
    exact ⟨extra ++ more, by rw [grown, is, List.append_assoc]⟩

/-- Every first rows of a later log, the earlier log's or more, are a log reached on the way. -/
theorem Later.through_take {capOf : Nat → Option Nat} {log later : List EmittedRow} (h : Later capOf log later)
    (k : Nat) (past : log.length ≤ k) : Later capOf (later.take k) later := by
  induction h with
  | now => rw [List.take_of_length_le past]; exact .now
  | begin _ ih =>
    rcases (begin_grows _).take k with kept | whole
    · rw [kept]; exact .begin ih
    · rw [whole]; exact .now
  | emit attempt session _ ih =>
    rcases (emit_grows _ attempt session _).take k with kept | whole
    · rw [kept]; exact .emit attempt session ih
    · rw [whole]; exact .now
  | finish _ ih =>
    rcases (finish_grows _).take k with kept | whole
    · rw [kept]; exact .finish ih
    · rw [whole]; exact .now

/-- A reader of any life reads, in every later log, the rows it read before, with any new
ones after them: no row is changed or taken back. -/
theorem Later.rows_prefix {capOf : Nat → Option Nat} {log later : List EmittedRow} (h : Later capOf log later)
    (life : Nat) : rowsOf life log <+: rowsOf life later := by
  obtain ⟨extra, is⟩ := h.extends
  rw [is, rowsOf_append]
  exact List.prefix_append _ _

/-- The numbers that the emitted rows of a life hold, in the order of the log, are 0, 1, …,
n − 1, n the rows of the life: the rows of each life are numbered in the order they were
emitted, none twice and none passed over. -/
theorem Reachable.seq_numbered {capOf : Nat → Option Nat} {log : List EmittedRow} (h : Reachable capOf log)
    (life : Nat) : (rowsOf life log).map (·.1) = List.range (rowsOf life log).length := by
  induction h with
  | now => rfl
  | begin _ ih => simpa [Emitted.begin, rowsOf] using ih
  | @emit later attempt session _ ih =>
    rcases emit_log ((currentLife later).bind capOf) attempt session later with same | ⟨into, _, _, _, is⟩
    · rw [same]; exact ih
    · rw [is]
      by_cases same : into = life
      · subst same
        simp [rowsOf, List.range_succ, ih]
      · simpa [rowsOf, same] using ih
  | @finish later _ ih =>
    rcases finish_log later with same | ⟨_, _, _, is⟩
    · rw [same]; exact ih
    · rw [is]; simpa [rowsOf] using ih

/-- The row an emit numbers `n` is the `n`th row of its life in every later log. -/
theorem Later.numbered {capOf : Nat → Option Nat} {log later : List EmittedRow} {maxEmitted : Option Nat}
    {attempt : Nat} {session : String} {n life : Nat}
    (answered : (Emitted.emit maxEmitted attempt session log).2 = .ok n) (current : currentLife log = some life)
    (h : Later capOf (Emitted.emit maxEmitted attempt session log).1 later) :
    (rowsOf life later)[n]? = some (n, attempt, session) := by
  obtain ⟨into, current', number, rows⟩ := emit_number maxEmitted attempt session log n answered
  rw [current] at current'
  cases current'
  obtain ⟨rest, is⟩ := h.rows_prefix life
  rw [← is, rows, number, List.append_assoc]
  simp

/-- Of two emits into one life, the later answers the greater number. -/
theorem Later.numbers_increase {capOf : Nat → Option Nat} {log later : List EmittedRow}
    {maxEmitted maxEmitted' : Option Nat} {attempt attempt' : Nat} {session session' : String} {n n' life : Nat}
    (first : (Emitted.emit maxEmitted attempt session log).2 = .ok n) (current : currentLife log = some life)
    (h : Later capOf (Emitted.emit maxEmitted attempt session log).1 later)
    (second : (Emitted.emit maxEmitted' attempt' session' later).2 = .ok n') (current' : currentLife later = some life) :
    n < n' := by
  obtain ⟨into, at_, number, rows⟩ := emit_number maxEmitted attempt session log n first
  rw [current] at at_
  cases at_
  obtain ⟨into', at', number', _⟩ := emit_number maxEmitted' attempt' session' later n' second
  rw [current'] at at'
  cases at'
  have grows := (h.rows_prefix life).length_le
  rw [rows] at grows
  simp at grows
  omega

/-- A life holds at most the rows its cap allows, when every emit into it passed that cap. -/
theorem Reachable.capped {capOf : Nat → Option Nat} {log : List EmittedRow} (h : Reachable capOf log)
    (life cap : Nat) (capped : capOf life = some cap) : (rowsOf life log).length ≤ cap := by
  induction h with
  | now => simp [rowsOf]
  | begin _ ih => simpa [Emitted.begin, rowsOf] using ih
  | @emit later attempt session _ ih =>
    rcases emit_log ((currentLife later).bind capOf) attempt session later with same | ⟨into, current, _, fits, is⟩
    · rw [same]; exact ih
    · rw [is]
      by_cases same : into = life
      · subst same
        simp only [current, Option.bind_some, capped, room, decide_eq_true_eq] at fits
        simp [rowsOf]
        omega
      · simpa [rowsOf, same] using ih
  | @finish later _ ih =>
    rcases finish_log later with same | ⟨_, _, _, is⟩
    · rw [same]; exact ih
    · rw [is]; simpa [rowsOf] using ih

/-- info: 'Contraagent.Emitted.Reachable.seq_numbered' depends on axioms: [propext] -/
#guard_msgs in
#print axioms Reachable.seq_numbered

end Contraagent.Emitted
