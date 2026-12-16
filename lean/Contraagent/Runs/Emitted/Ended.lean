import Contraagent.Runs.Emitted.Lives

/-!
# A life ends once, with the rows it holds

Of the description of a task's emitted rows, in every log they reach (`Reachable`).

A life has at most one `ended` row, and the count it holds is the number of rows the life
holds (`Reachable.ends`, `Reachable.ended_once`, `Reachable.ended_count`). Nothing of a life
follows its `ended` row: no later row of the log names that life
(`Reachable.none_after_ended`), and once a life is complete, no change adds a row to it or
ends it again (`Later.complete_kept`). What a resume gives the flow driver of a task it
skips is the number of rows of the life its journal row names, only when that life is
complete (`Reachable.countOf_rows`, `countOf_cut`), and it stays the same in every later log
(`Later.countOf_kept`).
-/

namespace Contraagent.Emitted

theorem mem_rowsOf {rows : List EmittedRow} {life seq attempt : Nat} {session : String} {carriedFrom : Option Nat}
    (mem : EmittedRow.emitted life seq attempt session carriedFrom ∈ rows) : (seq, attempt, session) ∈ rowsOf life rows := by
  obtain ⟨before, after, is⟩ := List.append_of_mem mem
  rw [is]
  simp [rowsOf]

theorem mem_asksOf {rows : List EmittedRow} {life number attempt : Nat} {session : String}
    (mem : EmittedRow.asked life number attempt session ∈ rows) : (number, attempt, session) ∈ asksOf life rows := by
  obtain ⟨before, after, is⟩ := List.append_of_mem mem
  rw [is]
  simp [asksOf]

theorem mem_endsOf {rows : List EmittedRow} {life count : Nat} (mem : EmittedRow.ended life count ∈ rows) :
    count ∈ endsOf life rows := by
  obtain ⟨before, after, is⟩ := List.append_of_mem mem
  rw [is]
  simp [endsOf]

/-- What every log keeps of each life: no `ended` row, or one that holds the number of rows
the life holds. -/
theorem Reachable.ends {capOf askCapOf : Nat → Option Nat} {log : List EmittedRow} (h : Reachable capOf askCapOf log)
    (life : Nat) : endsOf life log = [] ∨ endsOf life log = [(rowsOf life log).length] := by
  induction h with
  | now => exact Or.inl rfl
  | begin _ _ ih => simpa [Emitted.begin, rowsOf, endsOf] using ih
  | @emit later carriedFrom attempt session _ ih =>
    rcases emit_log ((currentLife later).bind capOf) attempt session later carriedFrom with same | ⟨into, _, running, _, is⟩
    · rw [same]; exact ih
    · rw [is]
      by_cases same : into = life
      · subst same
        simp only [complete, Bool.not_eq_false', List.isEmpty_iff] at running
        exact Or.inl (by simp [endsOf, running])
      · simpa [rowsOf, endsOf, same] using ih
  | @finish later _ ih =>
    rcases finish_log later with same | ⟨into, _, running, is⟩
    · rw [same]; exact ih
    · rw [is]
      by_cases same : into = life
      · subst same
        simp only [complete, Bool.not_eq_false', List.isEmpty_iff] at running
        exact Or.inr (by simp [endsOf, rowsOf, running])
      · simpa [rowsOf, endsOf, same] using ih
  | @ask later attempt session same _ ih =>
    rcases ask_log ((currentLife later).bind askCapOf) attempt session same later with same' | ⟨_, _, _, _, _, is⟩
    · rw [same']; exact ih
    · rw [is]; simpa [rowsOf, endsOf] using ih

/-- A life has at most one `ended` row. -/
theorem Reachable.ended_once {capOf askCapOf : Nat → Option Nat} {log : List EmittedRow} (h : Reachable capOf askCapOf log)
    (life : Nat) : (endsOf life log).length ≤ 1 := by
  rcases h.ends life with none_ | one <;> simp [*]

/-- An `ended` row holds the number of rows its life holds. -/
theorem Reachable.ended_count {capOf askCapOf : Nat → Option Nat} {log : List EmittedRow} (h : Reachable capOf askCapOf log)
    (life n : Nat) (ended : EmittedRow.ended life n ∈ log) : n = (rowsOf life log).length := by
  have counted := mem_endsOf ended
  rcases h.ends life with none_ | one
  · simp [none_] at counted
  · simpa [one] using counted

/-- What a resume gives the flow driver is the number of rows of a complete life. -/
theorem Reachable.countOf_rows {capOf askCapOf : Nat → Option Nat} {log : List EmittedRow} (h : Reachable capOf askCapOf log)
    (life n : Nat) (counted : countOf life log = some n) :
    complete life log = true ∧ n = (rowsOf life log).length := by
  rcases h.ends life with none_ | one
  · simp [countOf, none_] at counted
  · simp only [countOf, one, List.head?_cons, Option.some.injEq] at counted
    exact ⟨by simp [complete, one], counted.symm⟩

/-- A resume gives nothing of a life that the run's end cut. -/
theorem countOf_cut (life : Nat) (log : List EmittedRow) (cut : complete life log = false) :
    countOf life log = none := by
  simp only [complete, Bool.not_eq_false', List.isEmpty_iff] at cut
  simp [countOf, cut]

/-- Begin, emit or finish: no change adds a row to a complete life or ends it again. -/
theorem begin_complete (life : Nat) (fingerprint : String) (log : List EmittedRow) :
    rowsOf life (begin fingerprint log).1 = rowsOf life log ∧ endsOf life (begin fingerprint log).1 = endsOf life log := by
  simp [Emitted.begin, rowsOf, endsOf]

theorem emit_complete_kept (maxEmitted : Option Nat) (attempt : Nat) (session : String) (log : List EmittedRow)
    (life : Nat) (done : complete life log = true) (carriedFrom : Option Nat := none) :
    rowsOf life (emit maxEmitted attempt session log carriedFrom).1 = rowsOf life log
      ∧ endsOf life (emit maxEmitted attempt session log carriedFrom).1 = endsOf life log := by
  rcases emit_log maxEmitted attempt session log carriedFrom with same | ⟨into, _, running, _, is⟩
  · rw [same]; exact ⟨rfl, rfl⟩
  · rw [is]
    have apart : into ≠ life := by
      intro same
      rw [same, done] at running
      cases running
    simp [rowsOf, endsOf, apart]

theorem finish_complete_kept (log : List EmittedRow) (life : Nat) (done : complete life log = true) :
    rowsOf life (finish log) = rowsOf life log ∧ endsOf life (finish log) = endsOf life log := by
  rcases finish_log log with same | ⟨into, _, running, is⟩
  · rw [same]; exact ⟨rfl, rfl⟩
  · rw [is]
    have apart : into ≠ life := by
      intro same
      rw [same, done] at running
      cases running
    simp [rowsOf, endsOf, apart]

theorem ask_complete_kept (maxAsks : Option Nat) (attempt : Nat) (session : String) (same : Nat → Bool)
    (log : List EmittedRow) (life : Nat) (done : complete life log = true) :
    rowsOf life (ask maxAsks attempt session same log).1 = rowsOf life log
      ∧ endsOf life (ask maxAsks attempt session same log).1 = endsOf life log
      ∧ asksOf life (ask maxAsks attempt session same log).1 = asksOf life log := by
  rcases ask_log maxAsks attempt session same log with same' | ⟨into, _, running, _, _, is⟩
  · rw [same']; exact ⟨rfl, rfl, rfl⟩
  · rw [is]
    have apart : into ≠ life := by
      intro same
      rw [same, done] at running
      cases running
    simp [rowsOf, endsOf, asksOf, apart]

/-- Once a life is complete, every later log holds the same rows of it and the same `ended`
row. -/
theorem Later.complete_kept {capOf askCapOf : Nat → Option Nat} {log later : List EmittedRow} {life : Nat}
    (done : complete life log = true) (h : Later capOf askCapOf log later) :
    rowsOf life later = rowsOf life log ∧ endsOf life later = endsOf life log := by
  induction h with
  | now => exact ⟨rfl, rfl⟩
  | @begin later _ _ ih =>
    obtain ⟨rows, ends⟩ := begin_complete life _ later
    exact ⟨rows.trans ih.1, ends.trans ih.2⟩
  | @emit later carriedFrom attempt session _ ih =>
    have still : complete life later = true := by rw [complete, ih.2]; exact done
    obtain ⟨rows, ends⟩ := emit_complete_kept ((currentLife later).bind capOf) attempt session later life still carriedFrom
    exact ⟨rows.trans ih.1, ends.trans ih.2⟩
  | @finish later _ ih =>
    have still : complete life later = true := by rw [complete, ih.2]; exact done
    obtain ⟨rows, ends⟩ := finish_complete_kept later life still
    exact ⟨rows.trans ih.1, ends.trans ih.2⟩
  | @ask later attempt session same _ ih =>
    have still : complete life later = true := by rw [complete, ih.2]; exact done
    obtain ⟨rows, ends, _⟩ := ask_complete_kept ((currentLife later).bind askCapOf) attempt session same later life still
    exact ⟨rows.trans ih.1, ends.trans ih.2⟩

/-- Once a life is complete, every later log holds the same questions of it. -/
theorem Later.complete_asks_kept {capOf askCapOf : Nat → Option Nat} {log later : List EmittedRow} {life : Nat}
    (done : complete life log = true) (h : Later capOf askCapOf log later) : asksOf life later = asksOf life log := by
  induction h with
  | now => rfl
  | begin _ _ ih => simpa [Emitted.begin, asksOf] using ih
  | @emit later carriedFrom attempt session reached ih =>
    rcases emit_log ((currentLife later).bind capOf) attempt session later carriedFrom with same | ⟨_, _, _, _, is⟩
    · rw [same]; exact ih
    · rw [is]; simpa [asksOf] using ih
  | @finish later _ ih =>
    rcases finish_log later with same | ⟨_, _, _, is⟩
    · rw [same]; exact ih
    · rw [is]; simpa [asksOf] using ih
  | @ask later attempt session same reached ih =>
    have still : complete life later = true := by
      rw [complete, (Later.complete_kept done reached).2]; exact done
    exact (ask_complete_kept ((currentLife later).bind askCapOf) attempt session same later life still).2.2.trans ih

/-- Nothing of a life follows its `ended` row: no later row of the log names that life,
neither an emitted row, nor another `ended` row, nor a `began` row, nor a question. -/
theorem Reachable.none_after_ended {capOf askCapOf : Nat → Option Nat} {log pre post : List EmittedRow} {life n : Nat}
    (h : Reachable capOf askCapOf log) (split : log = pre ++ .ended life n :: post) : ∀ row ∈ post, row.life ≠ life := by
  have first : log.take (pre.length + 1) = pre ++ [.ended life n] := by
    rw [split, show pre ++ .ended life n :: post = (pre ++ [.ended life n]) ++ post by simp]
    exact List.take_left' (by simp)
  have done : complete life (log.take (pre.length + 1)) = true := by
    rw [first]
    simp [complete, endsOf]
  obtain ⟨rows, ends⟩ := Later.complete_kept done (Later.through_take h _ (Nat.zero_le _))
  have asks := Later.complete_asks_kept done (Later.through_take h _ (Nat.zero_le _))
  rw [first] at rows ends asks
  rw [split] at rows ends asks
  have noRows : rowsOf life post = [] := by simpa [rowsOf] using rows
  have noEnds : endsOf life post = [] := by simpa [endsOf] using ends
  have noAsks : asksOf life post = [] := by simpa [asksOf] using asks
  have current := h.ended_current split
  obtain ⟨fingerprint, begun⟩ : ∃ fingerprint, EmittedRow.began life fingerprint ∈ pre := by
    rcases lifeAfter_some pre none life current with never | mem
    · cases never
    · exact mem
  obtain ⟨before, between, is⟩ := List.append_of_mem begun
  have once := h.began_once (pre := before) (post := between ++ .ended life n :: post) (life := life)
    (fingerprint := fingerprint)
    (by rw [split, is]; simp)
  intro row mem same
  cases row with
  | began l f =>
    simp only [EmittedRow.life] at same
    subst same
    exact once f (by simp [mem])
  | emitted l seq attempt session _ =>
    simp only [EmittedRow.life] at same
    subst same
    have := mem_rowsOf mem
    rw [noRows] at this
    cases this
  | ended l count =>
    simp only [EmittedRow.life] at same
    subst same
    have := mem_endsOf mem
    rw [noEnds] at this
    cases this
  | asked l number attempt session =>
    simp only [EmittedRow.life] at same
    subst same
    have := mem_asksOf mem
    rw [noAsks] at this
    cases this

/-- What a resume gives the flow driver of a life stays the same in every later log. -/
theorem Later.countOf_kept {capOf askCapOf : Nat → Option Nat} {log later : List EmittedRow} {life n : Nat}
    (counted : countOf life log = some n) (h : Later capOf askCapOf log later) : countOf life later = some n := by
  have done : complete life log = true := by
    cases ends : endsOf life log with
    | nil => simp [countOf, ends] at counted
    | cons _ _ => simp [complete, ends]
  rw [countOf, (Later.complete_kept done h).2]
  exact counted

/-- info: 'Contraagent.Emitted.Reachable.ends' depends on axioms: [propext] -/
#guard_msgs in
#print axioms Reachable.ends

end Contraagent.Emitted
