import Contraagent.Runs.Emitted.Told
import Contraagent.Runs.Emitted.Ended

/-!
# The questions of each life are numbered in the order they were asked

Of the description of a task's emitted rows, in every log they reach (`Reachable`): the
questions the tool `ask` appends (`Emitted.ask`).

A question is appended into the current life, numbered by the questions that life held, and the
tool asks the answer to that number (`ask_number`); it is refused when no life began, once
the life ended, and past the cap of the kind (`ask_notBegun`, `ask_ended`, `ask_full`). A question
with the value of one the life holds is not appended again: the tool asks the answer to that
one (`ask_same`). A question changes no row of any life, no `ended` row and no current life, so
the questions are numbered apart from the rows (`ask_rows_kept`), and every theorem about the
rows holds as it is. The numbers the questions of a life hold, in the order of the log, are 0,
1, …, n − 1 (`Reachable.asks_numbered`); the question an ask numbered `n` is the `n`th question of
its life in every later log (`Reachable.asked_numbered`); a life holds at most the questions its cap
allows when every question passed that cap (`Reachable.asks_capped`); and no question of a life
follows its `ended` row (`Reachable.no_ask_after_ended`). What a resume gives of the questions of
a skipped task is the number of questions of a complete life (`Reachable.asksCount_asks`), the
same in every later log (`Later.asksCount_kept`). A new session is told the questions of the
current life, numbered 0, 1, …, n − 1, and what one session was told is the first questions a
later session of the same life is told (`Reachable.toldAsks_numbered`, `Later.toldAsks_prefix`).
-/

namespace Contraagent.Emitted

/-! ## A question -/

/-- A question with the value of one the current life holds is not appended again: the tool
asks the answer to the first question of the life with that value. -/
theorem ask_same (maxAsks : Option Nat) (attempt : Nat) (session : String) (same : Nat → Bool)
    (log : List EmittedRow) (life : Nat) (current : currentLife log = some life) (running : complete life log = false)
    {number : Nat} (found : (List.range (asksOf life log).length).find? same = some number) :
    ask maxAsks attempt session same log = (log, .ok number)
      ∧ number < (asksOf life log).length ∧ same number = true := by
  refine ⟨by simp [ask, current, running, found], ?_, ?_⟩
  · exact List.mem_range.mp (List.mem_of_find?_eq_some found)
  · exact List.find?_some found

/-- A question that is not refused is one of the current life: either one the life held, of the
same value, for which nothing is appended; or the next question of the life, numbered by the
questions it held, appended with the attempt and the session that asked it. -/
theorem ask_number (maxAsks : Option Nat) (attempt : Nat) (session : String) (same : Nat → Bool)
    (log : List EmittedRow) (n : Nat) (answered : (ask maxAsks attempt session same log).2 = .ok n) :
    ∃ life, currentLife log = some life ∧ complete life log = false
      ∧ (((ask maxAsks attempt session same log).1 = log ∧ n < (asksOf life log).length ∧ same n = true)
        ∨ (n = (asksOf life log).length
          ∧ asksOf life (ask maxAsks attempt session same log).1 = asksOf life log ++ [(n, attempt, session)])) := by
  cases current : currentLife log with
  | none => simp [ask, current] at answered
  | some life =>
    by_cases ended : complete life log = true
    · simp [ask, current, ended] at answered
    · have running : complete life log = false := by simpa using ended
      refine ⟨life, rfl, running, ?_⟩
      cases found : (List.range (asksOf life log).length).find? same with
      | some number =>
        obtain ⟨is, within, holds⟩ := ask_same maxAsks attempt session same log life current running found
        rw [is] at answered ⊢
        cases answered
        exact Or.inl ⟨rfl, within, holds⟩
      | none =>
        by_cases fits : room maxAsks (asksOf life log).length = true
        · have is : ask maxAsks attempt session same log
              = (log ++ [.asked life (asksOf life log).length attempt session], .ok (asksOf life log).length) := by
            simp [ask, current, running, found, fits]
          rw [is] at answered ⊢
          cases answered
          exact Or.inr ⟨rfl, by simp [asksOf]⟩
        · simp [ask, current, running, found, fits] at answered

/-- No question is asked before a life began. -/
theorem ask_notBegun (maxAsks : Option Nat) (attempt : Nat) (session : String) (same : Nat → Bool)
    (log : List EmittedRow) (none_ : currentLife log = none) :
    ask maxAsks attempt session same log = (log, .error .notBegun) := by
  simp [ask, none_]

/-- No question is asked into a life that ended. -/
theorem ask_ended (maxAsks : Option Nat) (attempt : Nat) (session : String) (same : Nat → Bool)
    (log : List EmittedRow) (life : Nat) (current : currentLife log = some life) (done : complete life log = true) :
    ask maxAsks attempt session same log = (log, .error .ended) := by
  simp [ask, current, done]

/-- A new question is refused, as `full`, by a life that holds as many questions as its cap
allows. -/
theorem ask_full (cap : Nat) (attempt : Nat) (session : String) (same : Nat → Bool) (log : List EmittedRow)
    (life : Nat) (current : currentLife log = some life) (running : complete life log = false)
    (fresh : (List.range (asksOf life log).length).find? same = none)
    (held : cap ≤ (asksOf life log).length) :
    ask (some cap) attempt session same log = (log, .error .full) := by
  have : ¬ (asksOf life log).length < cap := by omega
  simp [ask, current, running, fresh, room, this]

/-- A question changes no row of any life, no `ended` row, no count a resume reads of the rows,
and not the current life: the questions are numbered apart from the rows. -/
theorem ask_rows_kept (maxAsks : Option Nat) (attempt : Nat) (session : String) (same : Nat → Bool)
    (log : List EmittedRow) (life : Nat) :
    rowsOf life (ask maxAsks attempt session same log).1 = rowsOf life log
      ∧ endsOf life (ask maxAsks attempt session same log).1 = endsOf life log
      ∧ countOf life (ask maxAsks attempt session same log).1 = countOf life log
      ∧ currentLife (ask maxAsks attempt session same log).1 = currentLife log
      ∧ lives (ask maxAsks attempt session same log).1 = lives log := by
  rcases ask_log maxAsks attempt session same log with same' | ⟨_, _, _, _, _, is⟩
  · rw [same']; exact ⟨rfl, rfl, rfl, rfl, rfl⟩
  · rw [is]; simp [rowsOf, endsOf, countOf, lives]

/-- Nor does a question change what a new session is told of the rows. -/
theorem ask_told (maxAsks : Option Nat) (attempt : Nat) (session : String) (same : Nat → Bool)
    (log : List EmittedRow) : told (ask maxAsks attempt session same log).1 = told log := by
  obtain ⟨_, _, _, current, _⟩ := ask_rows_kept maxAsks attempt session same log 0
  unfold told
  rw [current]
  cases currentLife log with
  | none => rfl
  | some life => exact (ask_rows_kept maxAsks attempt session same log life).1

/-- An emit, a begin or a finish changes no question of any life. -/
theorem emit_asks_kept (maxEmitted : Option Nat) (attempt : Nat) (session : String) (log : List EmittedRow)
    {carriedFrom : Option Nat} (life : Nat) : asksOf life (emit maxEmitted attempt session log carriedFrom).1 = asksOf life log := by
  rcases emit_log maxEmitted attempt session log carriedFrom with same | ⟨_, _, _, _, is⟩
  · rw [same]
  · rw [is]; simp [asksOf]

theorem begin_asks_kept (fingerprint : String) (log : List EmittedRow) (life : Nat) :
    asksOf life (begin fingerprint log).1 = asksOf life log := by
  simp [Emitted.begin, asksOf]

theorem finish_asks_kept (log : List EmittedRow) (life : Nat) : asksOf life (finish log) = asksOf life log := by
  rcases finish_log log with same | ⟨_, _, _, is⟩
  · rw [same]
  · rw [is]; simp [asksOf]

/-! ## Every log reached -/

/-- A reader of the questions of any life reads, in every later log, the questions it read
before, with any new ones after them. -/
theorem Later.asks_prefix {capOf askCapOf : Nat → Option Nat} {log later : List EmittedRow}
    (h : Later capOf askCapOf log later) (life : Nat) : asksOf life log <+: asksOf life later := by
  obtain ⟨extra, is⟩ := h.extends
  rw [is, asksOf_append]
  exact List.prefix_append _ _

/-- The numbers that the questions of a life hold, in the order of the log, are 0, 1, …, n − 1,
n the questions of the life: none twice and none passed over. -/
theorem Reachable.asks_numbered {capOf askCapOf : Nat → Option Nat} {log : List EmittedRow}
    (h : Reachable capOf askCapOf log) (life : Nat) :
    (asksOf life log).map (·.1) = List.range (asksOf life log).length := by
  induction h with
  | now => rfl
  | begin _ _ ih => simpa [Emitted.begin, asksOf] using ih
  | @emit later carriedFrom attempt session _ ih => rw [emit_asks_kept]; exact ih
  | @finish later _ ih => rw [finish_asks_kept]; exact ih
  | @ask later attempt session same _ ih =>
    rcases ask_log ((currentLife later).bind askCapOf) attempt session same later with same' | ⟨into, _, _, _, _, is⟩
    · rw [same']; exact ih
    · rw [is]
      by_cases at_ : into = life
      · subst at_
        simp [asksOf, List.range_succ, ih]
      · simpa [asksOf, at_] using ih

/-- The question an ask answers `n` for is held by its life as it answers. -/
theorem ask_within (maxAsks : Option Nat) (attempt : Nat) (session : String) (same : Nat → Bool)
    (log : List EmittedRow) {n life : Nat} (current : currentLife log = some life)
    (answered : (ask maxAsks attempt session same log).2 = .ok n) :
    n < (asksOf life (ask maxAsks attempt session same log).1).length := by
  obtain ⟨into, at_, _, ⟨kept, within, _⟩ | ⟨number, asks⟩⟩ := ask_number maxAsks attempt session same log n answered
  · rw [current] at at_; cases at_; rw [kept]; exact within
  · rw [current] at at_; cases at_; rw [asks, number]; simp

/-- The question an ask answers `n` for, the one the tool asks the answer to, is the
question numbered `n` of its life in every later log. -/
theorem Reachable.asked_numbered {capOf askCapOf : Nat → Option Nat} {log later : List EmittedRow}
    {maxAsks : Option Nat} {attempt : Nat} {session : String} {same : Nat → Bool} {n life : Nat}
    (reached : Reachable capOf askCapOf later) (h : Later capOf askCapOf (ask maxAsks attempt session same log).1 later)
    (current : currentLife log = some life) (answered : (ask maxAsks attempt session same log).2 = .ok n) :
    ∃ attempt' session', (asksOf life later)[n]? = some (n, attempt', session') := by
  have within := ask_within maxAsks attempt session same log current answered
  obtain ⟨rest, is⟩ := h.asks_prefix life
  have longer : n < (asksOf life later).length := by rw [← is, List.length_append]; omega
  have numbered := reached.asks_numbered life
  obtain ⟨⟨number, attempt', session'⟩, at_⟩ : ∃ q, (asksOf life later)[n]? = some q :=
    ⟨_, List.getElem?_eq_getElem longer⟩
  have : ((asksOf life later).map (·.1))[n]? = some number := by rw [List.getElem?_map, at_]; rfl
  rw [numbered, List.getElem?_range longer] at this
  cases this
  exact ⟨attempt', session', at_⟩

/-- A new question an ask appends is, in every later log, the question of its number, with the
attempt and the session that asked it. -/
theorem Later.asked_new {capOf askCapOf : Nat → Option Nat} {log later : List EmittedRow}
    {maxAsks : Option Nat} {attempt : Nat} {session : String} {same : Nat → Bool} {life : Nat}
    (h : Later capOf askCapOf (Emitted.ask maxAsks attempt session same log).1 later) (current : currentLife log = some life)
    (running : complete life log = false) (fresh : (List.range (asksOf life log).length).find? same = none)
    (fits : room maxAsks (asksOf life log).length = true) :
    (asksOf life later)[(asksOf life log).length]? = some ((asksOf life log).length, attempt, session) := by
  have is : Emitted.ask maxAsks attempt session same log
      = (log ++ [.asked life (asksOf life log).length attempt session], .ok (asksOf life log).length) := by
    simp [Emitted.ask, current, running, fresh, fits]
  obtain ⟨rest, more⟩ := h.asks_prefix life
  rw [is] at more
  rw [← more]
  simp [asksOf]

/-- A life holds at most the questions its cap allows, when every question into it passed that
cap. -/
theorem Reachable.asks_capped {capOf askCapOf : Nat → Option Nat} {log : List EmittedRow}
    (h : Reachable capOf askCapOf log) (life cap : Nat) (capped : askCapOf life = some cap) :
    (asksOf life log).length ≤ cap := by
  induction h with
  | now => simp [asksOf]
  | begin _ _ ih => simpa [Emitted.begin, asksOf] using ih
  | @emit later carriedFrom attempt session _ ih => rw [emit_asks_kept]; exact ih
  | @finish later _ ih => rw [finish_asks_kept]; exact ih
  | @ask later attempt session same _ ih =>
    rcases ask_log ((currentLife later).bind askCapOf) attempt session same later with
      same' | ⟨into, current, _, _, fits, is⟩
    · rw [same']; exact ih
    · rw [is]
      by_cases at_ : into = life
      · subst at_
        simp only [current, Option.bind_some, capped, room, decide_eq_true_eq] at fits
        simp [asksOf]
        omega
      · simpa [asksOf, at_] using ih

/-- No question of a life follows its `ended` row. -/
theorem Reachable.no_ask_after_ended {capOf askCapOf : Nat → Option Nat} {log pre post : List EmittedRow}
    {life n : Nat} (h : Reachable capOf askCapOf log) (split : log = pre ++ .ended life n :: post)
    (number attempt : Nat) (session : String) : EmittedRow.asked life number attempt session ∉ post :=
  fun mem => h.none_after_ended split _ mem rfl

/-- What a resume gives of the questions of a skipped task is the number of questions of a
complete life. -/
theorem Reachable.asksCount_asks {log : List EmittedRow} (life m : Nat) (counted : asksCountOf life log = some m) :
    complete life log = true ∧ m = (asksOf life log).length := by
  unfold asksCountOf at counted
  split at counted
  · rename_i done; cases counted; exact ⟨done, rfl⟩
  · cases counted

/-- What a resume gives of the questions of a life stays the same in every later log. -/
theorem Later.asksCount_kept {capOf askCapOf : Nat → Option Nat} {log later : List EmittedRow} {life m : Nat}
    (counted : asksCountOf life log = some m) (h : Later capOf askCapOf log later) :
    asksCountOf life later = some m := by
  obtain ⟨done, count⟩ := Reachable.asksCount_asks life m counted
  have still : complete life later = true := by rw [complete, (Later.complete_kept done h).2]; exact done
  simp [asksCountOf, still, Later.complete_asks_kept done h, count]

/-- A resume gives no count of the questions of a life that the run's end cut. -/
theorem asksCount_cut (life : Nat) (log : List EmittedRow) (cut : complete life log = false) :
    asksCountOf life log = none := by
  simp [asksCountOf, cut]

/-! ## What a new session is told -/

/-- A session is told the questions of the current life. -/
theorem toldAsks_current (log : List EmittedRow) (life : Nat) (current : currentLife log = some life) :
    toldAsks log = asksOf life log := by
  simp [toldAsks, current]

/-- The questions a session is told are numbered 0, 1, …, n − 1 in the order it is told them. -/
theorem Reachable.toldAsks_numbered {capOf askCapOf : Nat → Option Nat} {log : List EmittedRow}
    (h : Reachable capOf askCapOf log) : (toldAsks log).map (·.1) = List.range (toldAsks log).length := by
  cases current : currentLife log with
  | none => simp [toldAsks, current]
  | some life => rw [toldAsks_current log life current]; exact h.asks_numbered life

/-- What one session was told of the questions is the first questions a later session of the
same life is told. -/
theorem Later.toldAsks_prefix {capOf askCapOf : Nat → Option Nat} {log later : List EmittedRow}
    (h : Later capOf askCapOf log later) {life : Nat} (current : currentLife log = some life)
    (still : currentLife later = some life) : toldAsks log <+: toldAsks later := by
  rw [toldAsks_current log life current, toldAsks_current later life still]
  exact h.asks_prefix life

/-- info: 'Contraagent.Emitted.Reachable.asks_numbered' depends on axioms: [propext] -/
#guard_msgs in
#print axioms Reachable.asks_numbered

end Contraagent.Emitted
