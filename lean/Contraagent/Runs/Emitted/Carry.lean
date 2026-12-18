import Contraagent.Runs.Emitted.Told
import Contraagent.Runs.Emitted.Lives
import Contraagent.Runs.Emitted.Ended
import Contraagent.Runs.Emitted.Asks

/-!
# A carry begins a life with the rows of the life before it

Of the description of a task's emitted rows: a carry (`carry`) begins a new life as `begin` does,
and copies into it, in order, the rows of the life that was current, each as an emit of its
attempt and its session appends a row under the cap of the kind (`max_emitted`).

So a carry is a begin followed by emits, and a log a carry reaches is one the begins and the emits
reach, when the cap of the carry is the cap of the life it begins (`Later.carry`): every theorem of
the logs reached holds of it as it is, the rows of each life numbered 0, 1, … in order
(`Reachable.seq_numbered`), no row of a life after its end (`Reachable.none_after_ended`), the
count a resume gives of a life kept (`Later.countOf_kept`), and a session told the rows of the
current life (`told`). A carry into the current life, or into an earlier one, writes nothing, as a
begin does (`carry_stays`); a life a carry begins becomes the current life (`carry_current`), with
the fingerprint given (`carry_beganWith`).

The carried life's first rows are the rows of the life carried from, with their numbers, their
attempts and their sessions, in order: all of them, or as many as the cap allows (`carry_rows`),
and a new session of the task is told them (`carry_told`). The life carried from, and every life
before the carry, keeps its rows and its end, and no question is carried (`carry_kept`).
-/

namespace Contraagent.Emitted

/-- How many rows an emit after another may still append to a life that holds `held` rows under the
cap `maxEmitted`, of `n` rows given: `n`, or the room the cap leaves when that is less. -/
def roomFor (maxEmitted : Option Nat) (held n : Nat) : Nat :=
  match maxEmitted with
  | none => n
  | some cap => min (cap - held) n

/-- How many of `n` rows a carry copies under the cap `maxEmitted` into the life it begins. -/
def carryCount (maxEmitted : Option Nat) (n : Nat) : Nat :=
  roomFor maxEmitted 0 n

/-- The copies of a carry, as emits of `rows` in order under the cap `maxEmitted`, each with the life it
came from, `carriedFrom`. -/
def copyAll (maxEmitted carriedFrom : Option Nat) (rows : List (Nat × Nat × String)) (log : List EmittedRow) :
    List EmittedRow :=
  rows.foldl (fun acc row => (emit maxEmitted row.2.1 row.2.2 acc carriedFrom).1) log

/-- A carry is a begin followed by the copies, each with the life that was current, when the life it
names begins; else it writes nothing. -/
theorem carry_eq (maxEmitted : Option Nat) (fingerprint : String) (life : Nat) (log : List EmittedRow) :
    carry maxEmitted fingerprint life log
      = if begins life log then copyAll maxEmitted (currentLife log) (told log) (begin fingerprint life log) else log :=
  rfl

/-- A carry into the current life, or into an earlier one, writes nothing, as a begin does. -/
theorem carry_stays (maxEmitted : Option Nat) (fingerprint : String) (life : Nat) (log : List EmittedRow)
    (stays : begins life log = false) : carry maxEmitted fingerprint life log = log := by
  simp [carry_eq, stays]

theorem carry_opens (maxEmitted : Option Nat) (fingerprint : String) (life : Nat) (log : List EmittedRow)
    (opens : begins life log = true) :
    carry maxEmitted fingerprint life log
      = copyAll maxEmitted (currentLife log) (told log) (log ++ [.began life fingerprint]) := by
  simp [carry_eq, begin, opens]

/-- Every row of rows that name their lives names a life no later than the current life after
them. -/
theorem namedFrom_below (rows : List EmittedRow) :
    ∀ current, NamedFrom current rows → ∀ row ∈ rows, ∃ now, lifeAfter current rows = some now ∧ row.life ≤ now := by
  induction rows with
  | nil => intro _ _ row mem; cases mem
  | cons head rest ih =>
    intro current named row mem
    cases head with
    | began l f =>
      obtain ⟨_, more⟩ := named
      rcases List.mem_cons.mp mem with here | there
      · subst here
        obtain ⟨now, is, past⟩ := namedFrom_grows rest l more
        exact ⟨now, by simpa [lifeAfter] using is, by simpa [EmittedRow.life] using past⟩
      · simpa [lifeAfter] using ih (some l) more row there
    | emitted l seq attempt session _ =>
      obtain ⟨is, more⟩ := named
      rcases List.mem_cons.mp mem with here | there
      · subst here is
        obtain ⟨now, at_, past⟩ := namedFrom_grows rest l more
        exact ⟨now, by simpa [lifeAfter] using at_, by simpa [EmittedRow.life] using past⟩
      · simpa [lifeAfter] using ih current more row there
    | ended l count =>
      obtain ⟨is, more⟩ := named
      rcases List.mem_cons.mp mem with here | there
      · subst here is
        obtain ⟨now, at_, past⟩ := namedFrom_grows rest l more
        exact ⟨now, by simpa [lifeAfter] using at_, by simpa [EmittedRow.life] using past⟩
      · simpa [lifeAfter] using ih current more row there
    | asked l number attempt session =>
      obtain ⟨is, more⟩ := named
      rcases List.mem_cons.mp mem with here | there
      · subst here is
        obtain ⟨now, at_, past⟩ := namedFrom_grows rest l more
        exact ⟨now, by simpa [lifeAfter] using at_, by simpa [EmittedRow.life] using past⟩
      · simpa [lifeAfter] using ih current more row there

/-- Every row of a log reached names the current life or an earlier one. -/
theorem Reachable.below {capOf : Nat → Option Nat} {log : List EmittedRow} (h : Reachable capOf log) :
    ∀ row ∈ log, ∃ now, currentLife log = some now ∧ row.life ≤ now :=
  namedFrom_below log none h.named

/-- A log none of whose rows names `life` holds no row, no end and no question of it. -/
theorem none_of_life (life : Nat) :
    ∀ log : List EmittedRow, (∀ row ∈ log, row.life ≠ life) →
      rowsOf life log = [] ∧ endsOf life log = [] ∧ asksOf life log = [] := by
  intro log
  induction log with
  | nil => intro _; simp [rowsOf, endsOf, asksOf]
  | cons row rest ih =>
    intro apart
    have head := apart row (by simp)
    obtain ⟨r, e, a⟩ := ih fun other mem => apart other (by simp [mem])
    cases row <;> simp_all [rowsOf, endsOf, asksOf, EmittedRow.life]

/-- A log reached holds no row, no end and no question of a life that a begin would begin: one
after its current life. -/
theorem Reachable.after_empty {capOf : Nat → Option Nat} {log : List EmittedRow} (h : Reachable capOf log)
    {life : Nat} (opens : begins life log = true) :
    rowsOf life log = [] ∧ endsOf life log = [] ∧ asksOf life log = [] :=
  none_of_life life log fun row mem => by
    obtain ⟨now, is, past⟩ := h.below row mem
    simp only [begins, is, Option.all_some, decide_eq_true_eq] at opens
    omega


/-! ## The copies -/

/-- Copies under a cap the life already holds append nothing. -/
theorem copyAll_full (cap : Nat) (carriedFrom : Option Nat) (rows : List (Nat × Nat × String)) :
    ∀ (log : List EmittedRow) (life : Nat), currentLife log = some life → complete life log = false →
      cap ≤ (rowsOf life log).length → copyAll (some cap) carriedFrom rows log = log := by
  induction rows with
  | nil => intro _ _ _ _ _; rfl
  | cons row rest ih =>
    intro log life current running held
    simp only [copyAll, List.foldl_cons]
    rw [emit_full cap row.2.1 row.2.2 log life current running (by simp only [heldOf]; omega) carriedFrom]
    exact ih log life current running held

/-- What the copies change: they append emitted rows of the current life only, and keep it
current, not complete, with every other life's rows, every end and every question as they were;
the current life gains the rows copied, those the cap leaves room for, each numbered by the rows
the life held, which is its own number when the rows continue the life's numbers. -/
theorem copyAll_rows (maxEmitted carriedFrom : Option Nat) (rows : List (Nat × Nat × String)) :
    ∀ (log : List EmittedRow) (life : Nat), currentLife log = some life → complete life log = false →
      asksOf life log = [] → rows.map (·.1) = List.range' (rowsOf life log).length rows.length →
      currentLife (copyAll maxEmitted carriedFrom rows log) = some life
        ∧ (∀ other, other ≠ life → rowsOf other (copyAll maxEmitted carriedFrom rows log) = rowsOf other log)
        ∧ (∀ other, endsOf other (copyAll maxEmitted carriedFrom rows log) = endsOf other log)
        ∧ (∀ other, asksOf other (copyAll maxEmitted carriedFrom rows log) = asksOf other log)
        ∧ rowsOf life (copyAll maxEmitted carriedFrom rows log)
          = rowsOf life log ++ rows.take (roomFor maxEmitted (rowsOf life log).length rows.length) := by
  induction rows with
  | nil => intro log life current _ _ _; simp [copyAll, roomFor]; cases maxEmitted <;> simp [current]
  | cons row rest ih =>
    intro log life current running noAsks numbers
    have heldIs : heldOf life log = (rowsOf life log).length := by simp [heldOf, noAsks]
    obtain ⟨seq, attempt, session⟩ := row
    simp only [List.map_cons, List.length_cons, List.range'_succ, List.cons.injEq] at numbers
    obtain ⟨first, numbers⟩ := numbers
    subst first
    by_cases fits : room maxEmitted (rowsOf life log).length = true
    · have step : emit maxEmitted attempt session log carriedFrom
          = (log ++ [.emitted life (rowsOf life log).length attempt session carriedFrom],
            .ok (rowsOf life log).length) := by
        simp [emit, current, running, heldIs, fits]
      have current' : currentLife (log ++ [.emitted life (rowsOf life log).length attempt session carriedFrom]) = some life := by
        simpa using current
      have running' : complete life (log ++ [.emitted life (rowsOf life log).length attempt session carriedFrom]) = false := by
        simpa [complete, endsOf] using running
      have held' : (rowsOf life (log ++ [.emitted life (rowsOf life log).length attempt session carriedFrom])).length
          = (rowsOf life log).length + 1 := by simp [rowsOf]
      have numbers' : rest.map (·.1)
          = List.range' (rowsOf life (log ++ [.emitted life (rowsOf life log).length attempt session carriedFrom])).length
            rest.length := by rw [held']; exact numbers
      have noAsks' : asksOf life (log ++ [.emitted life (rowsOf life log).length attempt session carriedFrom]) = [] := by
        simpa [asksOf] using noAsks
      obtain ⟨c, other, ends, asks, these⟩ := ih _ life current' running' noAsks' numbers'
      have unfold : copyAll maxEmitted carriedFrom (((rowsOf life log).length, attempt, session) :: rest) log
          = copyAll maxEmitted carriedFrom rest (log ++ [.emitted life (rowsOf life log).length attempt session carriedFrom]) := by
        simp only [copyAll, List.foldl_cons, step]
      rw [unfold]
      refine ⟨c, fun o apart => ?_, fun o => ?_, fun o => ?_, ?_⟩
      · rw [other o apart]; simp [rowsOf, Ne.symm apart]
      · rw [ends o]; simp [endsOf]
      · rw [asks o]; simp [asksOf]
      · rw [these, held']
        have room' : roomFor maxEmitted (rowsOf life log).length (rest.length + 1)
            = roomFor maxEmitted ((rowsOf life log).length + 1) rest.length + 1 := by
          cases maxEmitted with
          | none => rfl
          | some cap => simp [room] at fits; simp [roomFor]; omega
        simp only [List.length_cons]
        rw [room', List.take_succ_cons]
        simp [rowsOf]
    · cases maxEmitted with
      | none => simp [room] at fits
      | some cap =>
        have held : cap ≤ (rowsOf life log).length := by simp [room] at fits; omega
        rw [copyAll_full cap carriedFrom _ log life current running held]
        refine ⟨current, fun _ _ => rfl, fun _ => rfl, fun _ => rfl, ?_⟩
        have : cap - (rowsOf life log).length = 0 := by omega
        simp [roomFor, this]

/-! ## A carry -/

/-- A carry of a log in which no life began is a begin. -/
theorem carry_unbegun (maxEmitted : Option Nat) (fingerprint : String) (life : Nat) (log : List EmittedRow)
    (none_ : currentLife log = none) : carry maxEmitted fingerprint life log = begin fingerprint life log := by
  have opens : begins life log = true := by simp [begins, none_]
  rw [carry_opens _ _ _ _ opens]
  simp [told, none_, copyAll, begin, opens]

/-- The life a carry begins is the current life, and it is not complete. -/
theorem carry_current {capOf : Nat → Option Nat} {log : List EmittedRow} (h : Reachable capOf log)
    (maxEmitted : Option Nat) (fingerprint : String) {life : Nat} (opens : begins life log = true) :
    currentLife (carry maxEmitted fingerprint life log) = some life
      ∧ complete life (carry maxEmitted fingerprint life log) = false := by
  obtain ⟨noRows, noEnds, noAsks⟩ := h.after_empty opens
  have numbers := h.told_numbered
  obtain ⟨c, _, ends, _, _⟩ := copyAll_rows maxEmitted (currentLife log) (told log) (log ++ [.began life fingerprint]) life
    (by simp) (by simp [complete, endsOf, noEnds]) (by simp [asksOf, noAsks])
    (by rw [numbers]; simp [rowsOf, noRows, List.range_eq_range'])
  rw [carry_opens _ _ _ _ opens]
  refine ⟨c, ?_⟩
  simp only [complete, ends]
  simp [endsOf, noEnds]

/-- The life a carry begins holds the fingerprint given in its `began` row. -/
theorem fingerprintAfter_append (current : Option String) (a b : List EmittedRow) :
    fingerprintAfter current (a ++ b) = fingerprintAfter (fingerprintAfter current a) b := by
  induction a generalizing current with
  | nil => rfl
  | cons row rest ih => cases row <;> simp [fingerprintAfter, ih]

theorem copyAll_beganWith (maxEmitted carriedFrom : Option Nat) (rows : List (Nat × Nat × String)) :
    ∀ log, beganWith (copyAll maxEmitted carriedFrom rows log) = beganWith log := by
  induction rows with
  | nil => intro _; rfl
  | cons row rest ih =>
    intro log
    simp only [copyAll, List.foldl_cons]
    rw [show rest.foldl _ _ = copyAll maxEmitted carriedFrom rest (emit maxEmitted row.2.1 row.2.2 log carriedFrom).1
      from rfl, ih]
    rcases emit_log maxEmitted row.2.1 row.2.2 log carriedFrom with same | ⟨_, _, _, _, is⟩
    · rw [same]
    · rw [is]; simp [beganWith, fingerprintAfter_append, fingerprintAfter]

theorem carry_beganWith (maxEmitted : Option Nat) (fingerprint : String) (life : Nat) (log : List EmittedRow)
    (opens : begins life log = true) : beganWith (carry maxEmitted fingerprint life log) = some fingerprint := by
  rw [carry_opens _ _ _ _ opens, copyAll_beganWith]
  simp [beganWith, fingerprintAfter_append, fingerprintAfter]

/-- The carried life's first rows are the rows of the life carried from, with their numbers, their
attempts and their sessions, in order: all of them, or the first as many as the cap allows. -/
theorem carry_rows {capOf : Nat → Option Nat} {log : List EmittedRow} (h : Reachable capOf log)
    (maxEmitted : Option Nat) (fingerprint : String) {life : Nat} (opens : begins life log = true) :
    rowsOf life (carry maxEmitted fingerprint life log)
      = (told log).take (carryCount maxEmitted (told log).length) := by
  obtain ⟨noRows, noEnds, noAsks⟩ := h.after_empty opens
  have numbers := h.told_numbered
  have begun : rowsOf life (log ++ [.began life fingerprint]) = [] := by simp [rowsOf, noRows]
  obtain ⟨_, _, _, _, these⟩ := copyAll_rows maxEmitted (currentLife log) (told log) (log ++ [.began life fingerprint]) life
    (by simp) (by simp [complete, endsOf, noEnds]) (by simp [asksOf, noAsks])
    (by rw [numbers, begun]; simp [List.range_eq_range'])
  rw [carry_opens _ _ _ _ opens, these, begun]
  rfl

/-- With no cap, or a cap no lower than the rows of the life carried from, the carried life's first
rows are every row of that life, in order. -/
theorem carry_rows_all {capOf : Nat → Option Nat} {log : List EmittedRow} (h : Reachable capOf log)
    (maxEmitted : Option Nat) (fingerprint : String) {life : Nat} (opens : begins life log = true)
    (fits : ∀ cap, maxEmitted = some cap → (told log).length ≤ cap) :
    rowsOf life (carry maxEmitted fingerprint life log) = told log := by
  rw [carry_rows h maxEmitted fingerprint opens]
  apply List.take_of_length_le
  cases maxEmitted with
  | none => simp [carryCount, roomFor]
  | some cap => have := fits cap rfl; simp [carryCount, roomFor]; omega

/-- A new session of the task is told the carried rows. -/
theorem carry_told {capOf : Nat → Option Nat} {log : List EmittedRow} (h : Reachable capOf log)
    (maxEmitted : Option Nat) (fingerprint : String) {life : Nat} (opens : begins life log = true) :
    told (carry maxEmitted fingerprint life log) = (told log).take (carryCount maxEmitted (told log).length) := by
  rw [told_current _ _ (carry_current h maxEmitted fingerprint opens).1, carry_rows h maxEmitted fingerprint opens]

/-- A carry keeps every life before the one it begins as it was: its rows and its end; it changes
no question of any life, and the carried life asks none. -/
theorem carry_kept {capOf : Nat → Option Nat} {log : List EmittedRow} (h : Reachable capOf log)
    (maxEmitted : Option Nat) (fingerprint : String) {life : Nat} (opens : begins life log = true) :
    (∀ earlier, earlier < life → rowsOf earlier (carry maxEmitted fingerprint life log) = rowsOf earlier log)
      ∧ (∀ other, endsOf other (carry maxEmitted fingerprint life log) = endsOf other log)
      ∧ (∀ other, asksOf other (carry maxEmitted fingerprint life log) = asksOf other log)
      ∧ asksOf life (carry maxEmitted fingerprint life log) = [] := by
  obtain ⟨noRows, noEnds, noAsks⟩ := h.after_empty opens
  have numbers := h.told_numbered
  obtain ⟨_, other, ends, asks, _⟩ := copyAll_rows maxEmitted (currentLife log) (told log) (log ++ [.began life fingerprint]) life
    (by simp) (by simp [complete, endsOf, noEnds]) (by simp [asksOf, noAsks])
    (by rw [numbers]; simp [rowsOf, noRows, List.range_eq_range'])
  rw [carry_opens _ _ _ _ opens]
  refine ⟨fun earlier below => ?_, fun o => ?_, fun o => ?_, ?_⟩
  · rw [other earlier (by omega)]; simp [rowsOf]
  · rw [ends o]; simp [endsOf]
  · rw [asks o]; simp [asksOf]
  · rw [asks]; simp [asksOf, noAsks]

/-! ## A carry is a begin followed by emits -/

theorem Later.copies {capOf : Nat → Option Nat} {log : List EmittedRow} (maxEmitted carriedFrom : Option Nat)
    (rows : List (Nat × Nat × String)) :
    ∀ (later : List EmittedRow) (life : Nat), Later capOf log later → currentLife later = some life →
      capOf life = maxEmitted → Later capOf log (copyAll maxEmitted carriedFrom rows later) := by
  induction rows with
  | nil => intro later _ h _ _; exact h
  | cons row rest ih =>
    intro later life h current cap
    simp only [Emitted.copyAll, List.foldl_cons]
    have step : Later capOf log (Emitted.emit maxEmitted row.2.1 row.2.2 later carriedFrom).1 := by
      have := Later.emit (carriedFrom := carriedFrom) row.2.1 row.2.2 h
      rw [current] at this
      simpa [cap] using this
    have current' : currentLife (Emitted.emit maxEmitted row.2.1 row.2.2 later carriedFrom).1 = some life := by
      rcases emit_log maxEmitted row.2.1 row.2.2 later carriedFrom with same | ⟨_, _, _, _, is⟩
      · rw [same]; exact current
      · rw [is]; simpa using current
    exact ih _ life step current' cap

/-- A carry is a begin followed by emits: a log a carry reaches is one the begins and the emits
reach, when the cap of the carry is the cap of the life it begins. So every theorem of the logs
reached holds of it. -/
theorem Later.carry {capOf : Nat → Option Nat} {log later : List EmittedRow}
    (h : Later capOf log later) (maxEmitted : Option Nat) (fingerprint : String) (life : Nat)
    (cap : capOf life = maxEmitted) :
    Later capOf log (Emitted.carry maxEmitted fingerprint life later) := by
  rw [carry_eq]
  split
  · rename_i opens
    exact Later.copies maxEmitted (currentLife later) (told later) _ life (.begin fingerprint life h)
      (by simp [Emitted.begin, opens]) cap
  · exact h

/-- A log a carry reaches from a log reached is one reached. -/
theorem Reachable.carry {capOf : Nat → Option Nat} {log : List EmittedRow}
    (h : Reachable capOf log) (maxEmitted : Option Nat) (fingerprint : String) (life : Nat)
    (cap : capOf life = maxEmitted) : Reachable capOf (Emitted.carry maxEmitted fingerprint life log) :=
  Later.carry h maxEmitted fingerprint life cap

/-! ## The life a row was first emitted in -/

/-- A row a session emitted, and a row the log does not hold, is named by its own life
(`firstLife`). -/
theorem firstLife_emitted {log : List EmittedRow} {life seq : Nat} (emitted : carriedFromOf life seq log = none) :
    firstLife log life seq = life := by
  unfold firstLife
  rw [emitted]

/-- A copy a carry made is named as the row it copied, the row of its number in the life it came
from (`firstLife`): so the invocation that carries a row, a later one that carries the copy again,
and one that skips the task name it by one life, the life it was first emitted in. -/
theorem firstLife_copy {log : List EmittedRow} {life seq source : Nat} (copied : carriedFromOf life seq log = some source)
    (earlier : source < life) : firstLife log life seq = firstLife log source seq := by
  conv => lhs; unfold firstLife
  rw [copied]
  simp [earlier]

/-- info: 'Contraagent.Emitted.carry_rows' depends on axioms: [propext, Quot.sound] -/
#guard_msgs in
#print axioms carry_rows

end Contraagent.Emitted
