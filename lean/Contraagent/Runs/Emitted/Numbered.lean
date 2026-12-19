import Contraagent.Runs.Emitted

/-!
# The rows of each life are numbered in the order they were emitted

Of the description of a task's emitted rows, in every log they reach (`Reachable`): from no
log, by any begins, emits, finishes and questions, in any order, so also by the tool calls of
one launch that run at once. Each takes its turn under the lock.

The numbers that the emitted rows of a life hold, in the order of the log, are 0, 1, …,
n − 1, n the rows of the life (`Reachable.seq_numbered`). An emit that is not refused
answers the number of rows its life held, and writes its row with that number as the next
row of that life (`emit_number`). Every change appends to the log (`Later.extends`), so a
reader of any life reads, in every later log, the rows it read before, with any new ones
after them (`Later.rows_prefix`): the row an emit numbers `n` is the `n`th row of its life in
every later log (`Later.numbered`), and of two emits into one life the later answers the
greater number (`Later.numbers_increase`). A life holds at most the rows and questions together
that its cap allows when every emit and every question into it passed that cap
(`Reachable.capped`).
-/

namespace Contraagent.Emitted

/-! ## Reading a log that grows -/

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

@[simp] theorem currentLife_began (log : List EmittedRow) (life : Nat) (fingerprint : String) :
    currentLife (log ++ [.began life fingerprint]) = some life := by
  simp [currentLife, lifeAfter]

@[simp] theorem currentLife_emitted (log : List EmittedRow) (life seq attempt : Nat) (session : String)
    (carriedFrom : Option Nat) : currentLife (log ++ [.emitted life seq attempt session carriedFrom]) = currentLife log := by
  simp [currentLife, lifeAfter]

@[simp] theorem currentLife_ended (log : List EmittedRow) (life count : Nat) :
    currentLife (log ++ [.ended life count]) = currentLife log := by
  simp [currentLife, lifeAfter]

@[simp] theorem currentLife_asked (log : List EmittedRow) (life number attempt : Nat) (session : String) :
    currentLife (log ++ [.asked life number attempt session]) = currentLife log := by
  simp [currentLife, lifeAfter]

@[simp] theorem asksOf_append (life : Nat) (a b : List EmittedRow) :
    asksOf life (a ++ b) = asksOf life a ++ asksOf life b := by
  induction a with
  | nil => simp [asksOf]
  | cons row rest ih => cases row <;> simp [asksOf, ih]

/-- The current life is one that a `began` row of the log names, or the one before it. -/
theorem lifeAfter_some (rows : List EmittedRow) :
    ∀ current life, lifeAfter current rows = some life →
      current = some life ∨ ∃ fingerprint, EmittedRow.began life fingerprint ∈ rows := by
  induction rows with
  | nil => intro current life is; exact Or.inl is
  | cons row rest ih =>
    intro current life is
    cases row with
    | began l f =>
      rcases ih (some l) life is with same | ⟨f', later⟩
      · exact Or.inr ⟨f, by simp at same; simp [same]⟩
      · exact Or.inr ⟨f', List.mem_cons_of_mem _ later⟩
    | emitted =>
      rcases ih current life is with same | ⟨f', later⟩
      · exact Or.inl same
      · exact Or.inr ⟨f', List.mem_cons_of_mem _ later⟩
    | ended =>
      rcases ih current life is with same | ⟨f', later⟩
      · exact Or.inl same
      · exact Or.inr ⟨f', List.mem_cons_of_mem _ later⟩
    | asked =>
      rcases ih current life is with same | ⟨f', later⟩
      · exact Or.inl same
      · exact Or.inr ⟨f', List.mem_cons_of_mem _ later⟩

/-! ## Each change -/

/-- A begin changes nothing, or, when the life it names `begins`, appends its `began` row. -/
theorem begin_log (fingerprint : String) (life : Nat) (log : List EmittedRow) :
    begin fingerprint life log = log
      ∨ (begins life log = true ∧ begin fingerprint life log = log ++ [.began life fingerprint]) := by
  unfold begin
  by_cases opens : begins life log = true
  · exact Or.inr ⟨opens, by simp [opens]⟩
  · exact Or.inl (by simp [opens])

@[simp] theorem rowsOf_begin (fingerprint : String) (life' life : Nat) (log : List EmittedRow) :
    rowsOf life (begin fingerprint life' log) = rowsOf life log := by
  rcases begin_log fingerprint life' log with same | ⟨_, is⟩
  · rw [same]
  · rw [is]; simp [rowsOf]

@[simp] theorem endsOf_begin (fingerprint : String) (life' life : Nat) (log : List EmittedRow) :
    endsOf life (begin fingerprint life' log) = endsOf life log := by
  rcases begin_log fingerprint life' log with same | ⟨_, is⟩
  · rw [same]
  · rw [is]; simp [endsOf]

@[simp] theorem asksOf_begin (fingerprint : String) (life' life : Nat) (log : List EmittedRow) :
    asksOf life (begin fingerprint life' log) = asksOf life log := by
  rcases begin_log fingerprint life' log with same | ⟨_, is⟩
  · rw [same]
  · rw [is]; simp [asksOf]

/-- An emit changes nothing, or writes its row into a current life that is not complete and
has room for it, numbered by the rows that life held, and answers that number. -/
theorem emit_log (maxEmitted : Option Nat) (attempt : Nat) (session : String) (log : List EmittedRow)
    (carriedFrom : Option Nat := none) :
    (emit maxEmitted attempt session log carriedFrom).1 = log
      ∨ ∃ life, currentLife log = some life ∧ complete life log = false
          ∧ room maxEmitted (heldOf life log) = true
          ∧ emit maxEmitted attempt session log carriedFrom
              = (log ++ [.emitted life (rowsOf life log).length attempt session carriedFrom],
                .ok (rowsOf life log).length) := by
  unfold emit
  cases current : currentLife log with
  | none => exact Or.inl rfl
  | some life =>
    by_cases ended : complete life log = true
    · exact Or.inl (by simp [ended])
    · by_cases fits : room maxEmitted (heldOf life log) = true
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
    {carriedFrom : Option Nat} (n : Nat) (answered : (emit maxEmitted attempt session log carriedFrom).2 = .ok n) :
    ∃ life, currentLife log = some life ∧ complete life log = false
      ∧ room maxEmitted (heldOf life log) = true
      ∧ emit maxEmitted attempt session log carriedFrom
          = (log ++ [.emitted life (rowsOf life log).length attempt session carriedFrom],
            .ok (rowsOf life log).length) := by
  unfold emit at answered ⊢
  cases current : currentLife log with
  | none => simp [current] at answered
  | some life =>
    simp only [current] at answered ⊢
    by_cases ended : complete life log = true
    · simp [ended] at answered
    · by_cases fits : room maxEmitted (heldOf life log) = true
      · exact ⟨life, rfl, by simpa using ended, fits, by simp [ended, fits]⟩
      · simp [ended, fits] at answered

/-- An emit that is not refused answers the number of rows its life held, and its row, with
that number, is the next row of that life, whatever its attempt and its session: the rows
of one life continue across correction rounds, hops and attempts. -/
theorem emit_number (maxEmitted : Option Nat) (attempt : Nat) (session : String) (log : List EmittedRow)
    {carriedFrom : Option Nat} (n : Nat) (answered : (emit maxEmitted attempt session log carriedFrom).2 = .ok n) :
    ∃ life, currentLife log = some life ∧ n = (rowsOf life log).length
      ∧ rowsOf life (emit maxEmitted attempt session log carriedFrom).1 = rowsOf life log ++ [(n, attempt, session)] := by
  obtain ⟨life, current, _, _, is⟩ := emit_answered maxEmitted attempt session log n answered
  rw [is] at answered ⊢
  cases answered
  exact ⟨life, current, rfl, by simp [rowsOf]⟩

/-- No emit is made into a life that is complete. -/
theorem emit_complete (maxEmitted : Option Nat) (attempt : Nat) (session : String) (log : List EmittedRow)
    (life : Nat) (current : currentLife log = some life) (done : complete life log = true)
    (carriedFrom : Option Nat := none) : emit maxEmitted attempt session log carriedFrom = (log, .error .ended) := by
  simp [emit, current, done]

/-- No emit is made before a life began. -/
theorem emit_notBegun (maxEmitted : Option Nat) (attempt : Nat) (session : String) (log : List EmittedRow)
    (none_ : currentLife log = none) (carriedFrom : Option Nat := none) :
    emit maxEmitted attempt session log carriedFrom = (log, .error .notBegun) := by
  simp [emit, none_]

/-- No emit is made into a life that holds as many rows and questions together as its cap
allows. -/
theorem emit_full (cap : Nat) (attempt : Nat) (session : String) (log : List EmittedRow) (life : Nat)
    (current : currentLife log = some life) (running : complete life log = false)
    (held : cap ≤ heldOf life log) (carriedFrom : Option Nat := none) :
    emit (some cap) attempt session log carriedFrom = (log, .error .full) := by
  have : ¬ heldOf life log < cap := by omega
  simp [emit, current, running, room, this]

/-- A question changes nothing, or writes its row into a current life that is not complete, holds
no question of the same value and has room for it among its rows and questions, numbered by the questions that life held, and
answers that number. -/
theorem ask_log (maxEmitted : Option Nat) (attempt : Nat) (session : String) (same : Nat → Bool) (log : List EmittedRow) :
    (ask maxEmitted attempt session same log).1 = log
      ∨ ∃ life, currentLife log = some life ∧ complete life log = false
          ∧ (List.range (asksOf life log).length).find? same = none
          ∧ room maxEmitted (heldOf life log) = true
          ∧ ask maxEmitted attempt session same log
              = (log ++ [.asked life (asksOf life log).length attempt session], .ok (asksOf life log).length) := by
  unfold ask
  cases current : currentLife log with
  | none => exact Or.inl rfl
  | some life =>
    by_cases ended : complete life log = true
    · exact Or.inl (by simp [ended])
    · cases found : (List.range (asksOf life log).length).find? same with
      | some number => exact Or.inl (by simp [ended, found])
      | none =>
        by_cases fits : room maxEmitted (heldOf life log) = true
        · exact Or.inr ⟨life, rfl, by simpa using ended, found, fits, by simp [ended, found, fits]⟩
        · exact Or.inl (by simp [ended, found, fits])

/-- Each change leaves the log as it was or appends one row to it. -/
def Grows (log next : List EmittedRow) : Prop :=
  next = log ∨ ∃ row, next = log ++ [row]

theorem begin_grows (fingerprint : String) (life : Nat) (log : List EmittedRow) :
    Grows log (begin fingerprint life log) := by
  rcases begin_log fingerprint life log with same | ⟨_, is⟩
  · exact Or.inl same
  · exact Or.inr ⟨_, is⟩

theorem emit_grows (maxEmitted : Option Nat) (attempt : Nat) (session : String) (log : List EmittedRow)
    (carriedFrom : Option Nat := none) : Grows log (emit maxEmitted attempt session log carriedFrom).1 := by
  rcases emit_log maxEmitted attempt session log carriedFrom with same | ⟨life, _, _, _, is⟩
  · exact Or.inl same
  · exact Or.inr ⟨.emitted life (rowsOf life log).length attempt session carriedFrom, by rw [is]⟩

theorem finish_grows (log : List EmittedRow) : Grows log (finish log) := by
  rcases finish_log log with same | ⟨life, _, _, is⟩
  · exact Or.inl same
  · exact Or.inr ⟨.ended life (rowsOf life log).length, is⟩

theorem ask_grows (maxEmitted : Option Nat) (attempt : Nat) (session : String) (same : Nat → Bool)
    (log : List EmittedRow) : Grows log (ask maxEmitted attempt session same log).1 := by
  rcases ask_log maxEmitted attempt session same log with same' | ⟨life, _, _, _, _, is⟩
  · exact Or.inl same'
  · exact Or.inr ⟨.asked life (asksOf life log).length attempt session, by rw [is]⟩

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

/-- The logs reached from `log`: by any begins, of any lives, with any fingerprints, emits,
finishes and questions, in any order. An emit and a question pass the cap of the life they are made
in (`capOf`, the `max_emitted` of the task's kind in the invocation of the run that began the
life); a question is compared with those of the life by any answer of the outside (`same`). An
emit names any life its row came from (`carriedFrom`), none for a row a session emits and the life
carried from for a copy of a carry. Every theorem holds for every `capOf`. -/
inductive Later (capOf : Nat → Option Nat) (log : List EmittedRow) : List EmittedRow → Prop
  | now : Later capOf log log
  | begin {later : List EmittedRow} (fingerprint : String) (life : Nat) :
      Later capOf log later → Later capOf log (Emitted.begin fingerprint life later)
  | emit {later : List EmittedRow} {carriedFrom : Option Nat} (attempt : Nat) (session : String) :
      Later capOf log later →
        Later capOf log (Emitted.emit ((currentLife later).bind capOf) attempt session later carriedFrom).1
  | finish {later : List EmittedRow} : Later capOf log later → Later capOf log (Emitted.finish later)
  | ask {later : List EmittedRow} (attempt : Nat) (session : String) (same : Nat → Bool) :
      Later capOf log later →
        Later capOf log (Emitted.ask ((currentLife later).bind capOf) attempt session same later).1

/-- The logs a task's emitted rows reach: from no log, by any begins, emits, finishes and
questions. -/
abbrev Reachable (capOf : Nat → Option Nat) (log : List EmittedRow) : Prop :=
  Later capOf [] log

/-- Every change appends: a later log holds the earlier one as its first rows. -/
theorem Later.extends {capOf : Nat → Option Nat} {log later : List EmittedRow} (h : Later capOf log later) :
    ∃ extra, later = log ++ extra := by
  induction h with
  | now => exact ⟨[], by simp⟩
  | begin _ _ _ ih =>
    obtain ⟨extra, is⟩ := ih
    obtain ⟨more, grown⟩ := (begin_grows _ _ _).extends
    exact ⟨extra ++ more, by rw [grown, is, List.append_assoc]⟩
  | emit attempt session _ ih =>
    obtain ⟨extra, is⟩ := ih
    obtain ⟨more, grown⟩ := (emit_grows _ attempt session _ _).extends
    exact ⟨extra ++ more, by rw [grown, is, List.append_assoc]⟩
  | finish _ ih =>
    obtain ⟨extra, is⟩ := ih
    obtain ⟨more, grown⟩ := (finish_grows _).extends
    exact ⟨extra ++ more, by rw [grown, is, List.append_assoc]⟩
  | ask attempt session same _ ih =>
    obtain ⟨extra, is⟩ := ih
    obtain ⟨more, grown⟩ := (ask_grows _ attempt session same _).extends
    exact ⟨extra ++ more, by rw [grown, is, List.append_assoc]⟩

/-- Every first rows of a later log, the earlier log's or more, are a log reached on the way. -/
theorem Later.through_take {capOf : Nat → Option Nat} {log later : List EmittedRow} (h : Later capOf log later)
    (k : Nat) (past : log.length ≤ k) : Later capOf (later.take k) later := by
  induction h with
  | now => rw [List.take_of_length_le past]; exact .now
  | begin _ _ _ ih =>
    rcases (begin_grows _ _ _).take k with kept | whole
    · rw [kept]; exact .begin _ _ ih
    · rw [whole]; exact .now
  | emit attempt session _ ih =>
    rcases (emit_grows _ attempt session _ _).take k with kept | whole
    · rw [kept]; exact .emit attempt session ih
    · rw [whole]; exact .now
  | finish _ ih =>
    rcases (finish_grows _).take k with kept | whole
    · rw [kept]; exact .finish ih
    · rw [whole]; exact .now
  | ask attempt session same _ ih =>
    rcases (ask_grows _ attempt session same _).take k with kept | whole
    · rw [kept]; exact .ask attempt session same ih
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
  | begin _ _ _ ih => simpa using ih
  | @emit later carriedFrom attempt session _ ih =>
    rcases emit_log ((currentLife later).bind capOf) attempt session later carriedFrom with same | ⟨into, _, _, _, is⟩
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
  | @ask later attempt session same _ ih =>
    rcases ask_log ((currentLife later).bind capOf) attempt session same later with same' | ⟨_, _, _, _, _, is⟩
    · rw [same']; exact ih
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

/-- A life holds at most the rows and questions together that its cap allows, when every emit
and every question into it passed that cap. -/
theorem Reachable.capped {capOf : Nat → Option Nat} {log : List EmittedRow} (h : Reachable capOf log)
    (life cap : Nat) (capped : capOf life = some cap) : heldOf life log ≤ cap := by
  induction h with
  | now => simp [heldOf, rowsOf, asksOf]
  | begin _ _ _ ih => simpa [heldOf] using ih
  | @emit later carriedFrom attempt session _ ih =>
    rcases emit_log ((currentLife later).bind capOf) attempt session later carriedFrom with same | ⟨into, current, _, fits, is⟩
    · rw [same]; exact ih
    · rw [is]
      by_cases same : into = life
      · subst same
        simp only [current, Option.bind_some, capped, room, decide_eq_true_eq] at fits
        simp only [heldOf] at fits ih ⊢
        simp [rowsOf, asksOf]
        omega
      · simpa [heldOf, rowsOf, asksOf, same] using ih
  | @finish later _ ih =>
    rcases finish_log later with same | ⟨_, _, _, is⟩
    · rw [same]; exact ih
    · rw [is]; simpa [heldOf, rowsOf, asksOf] using ih
  | @ask later attempt session same _ ih =>
    rcases ask_log ((currentLife later).bind capOf) attempt session same later with same' | ⟨into, current, _, _, fits, is⟩
    · rw [same']; exact ih
    · rw [is]
      by_cases same : into = life
      · subst same
        simp only [current, Option.bind_some, capped, room, decide_eq_true_eq] at fits
        simp only [heldOf] at fits ih ⊢
        simp [rowsOf, asksOf]
        omega
      · simpa [heldOf, rowsOf, asksOf, same] using ih

/-- info: 'Contraagent.Emitted.Reachable.seq_numbered' depends on axioms: [propext] -/
#guard_msgs in
#print axioms Reachable.seq_numbered

end Contraagent.Emitted
