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
current life (`told`). The life a carry begins is numbered as `begin` numbers it (`carry_life`),
and it begins with the fingerprint given (`carry_beganWith`).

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

/-- A carry is a begin followed by the copies, each with the life that was current. -/
theorem carry_eq (maxEmitted : Option Nat) (fingerprint : String) (log : List EmittedRow) :
    carry maxEmitted fingerprint log
      = (copyAll maxEmitted (currentLife log) (told log) (begin fingerprint log).1, lives log) := rfl

/-- Every row of a log a run reaches names a life that began: one below the number of lives. -/
theorem namedFrom_below (rows : List EmittedRow) :
    ∀ begun current, NamedFrom begun current rows → (∀ c, current = some c → c < begun) →
      ∀ row ∈ rows, row.life < begun + lives rows := by
  induction rows with
  | nil => intro _ _ _ _ row mem; cases mem
  | cons head rest ih =>
    intro begun current named below row mem
    cases head with
    | began l f =>
      obtain ⟨is, more⟩ := named
      rcases List.mem_cons.mp mem with here | there
      · subst here; simp [EmittedRow.life, lives]; omega
      · have := ih (begun + 1) (some l) more (fun c same => by cases same; omega) row there
        simp only [lives]; omega
    | emitted l seq attempt session _ =>
      obtain ⟨is, more⟩ := named
      rcases List.mem_cons.mp mem with here | there
      · subst here; have := below l is; simp [EmittedRow.life, lives]; omega
      · have := ih begun current more below row there; simpa [lives] using this
    | ended l count =>
      obtain ⟨is, more⟩ := named
      rcases List.mem_cons.mp mem with here | there
      · subst here; have := below l is; simp [EmittedRow.life, lives]; omega
      · have := ih begun current more below row there; simpa [lives] using this
    | asked l number attempt session =>
      obtain ⟨is, more⟩ := named
      rcases List.mem_cons.mp mem with here | there
      · subst here; have := below l is; simp [EmittedRow.life, lives]; omega
      · have := ih begun current more below row there; simpa [lives] using this

/-- Every row of a log reached names a life below the number of lives. -/
theorem Reachable.below {capOf askCapOf : Nat → Option Nat} {log : List EmittedRow} (h : Reachable capOf askCapOf log) :
    ∀ row ∈ log, row.life < lives log := by
  intro row mem
  have := namedFrom_below log 0 none h.named (fun _ is => nomatch is) row mem
  simpa using this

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

/-- A log reached holds no row of the life a begin would number next. -/
theorem Reachable.next_empty {capOf askCapOf : Nat → Option Nat} {log : List EmittedRow} (h : Reachable capOf askCapOf log) :
    rowsOf (lives log) log = [] ∧ endsOf (lives log) log = [] ∧ asksOf (lives log) log = [] :=
  none_of_life (lives log) log fun row mem => Nat.ne_of_lt (h.below row mem)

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
    rw [emit_full cap row.2.1 row.2.2 log life current running held carriedFrom]
    exact ih log life current running held

/-- What the copies change: they append emitted rows of the current life only, and keep it
current, not complete, with every other life's rows, every end and every question as they were;
the current life gains the rows copied, those the cap leaves room for, each numbered by the rows
the life held, which is its own number when the rows continue the life's numbers. -/
theorem copyAll_rows (maxEmitted carriedFrom : Option Nat) (rows : List (Nat × Nat × String)) :
    ∀ (log : List EmittedRow) (life : Nat), currentLife log = some life → complete life log = false →
      rows.map (·.1) = List.range' (rowsOf life log).length rows.length →
      currentLife (copyAll maxEmitted carriedFrom rows log) = some life
        ∧ lives (copyAll maxEmitted carriedFrom rows log) = lives log
        ∧ (∀ other, other ≠ life → rowsOf other (copyAll maxEmitted carriedFrom rows log) = rowsOf other log)
        ∧ (∀ other, endsOf other (copyAll maxEmitted carriedFrom rows log) = endsOf other log)
        ∧ (∀ other, asksOf other (copyAll maxEmitted carriedFrom rows log) = asksOf other log)
        ∧ rowsOf life (copyAll maxEmitted carriedFrom rows log)
          = rowsOf life log ++ rows.take (roomFor maxEmitted (rowsOf life log).length rows.length) := by
  induction rows with
  | nil => intro log life current _ _; simp [copyAll, roomFor]; cases maxEmitted <;> simp [current]
  | cons row rest ih =>
    intro log life current running numbers
    obtain ⟨seq, attempt, session⟩ := row
    simp only [List.map_cons, List.length_cons, List.range'_succ, List.cons.injEq] at numbers
    obtain ⟨first, numbers⟩ := numbers
    subst first
    by_cases fits : room maxEmitted (rowsOf life log).length = true
    · have step : emit maxEmitted attempt session log carriedFrom
          = (log ++ [.emitted life (rowsOf life log).length attempt session carriedFrom],
            .ok (rowsOf life log).length) := by
        simp [emit, current, running, fits]
      have current' : currentLife (log ++ [.emitted life (rowsOf life log).length attempt session carriedFrom]) = some life := by
        simpa using current
      have running' : complete life (log ++ [.emitted life (rowsOf life log).length attempt session carriedFrom]) = false := by
        simpa [complete, endsOf] using running
      have held' : (rowsOf life (log ++ [.emitted life (rowsOf life log).length attempt session carriedFrom])).length
          = (rowsOf life log).length + 1 := by simp [rowsOf]
      have numbers' : rest.map (·.1)
          = List.range' (rowsOf life (log ++ [.emitted life (rowsOf life log).length attempt session carriedFrom])).length
            rest.length := by rw [held']; exact numbers
      obtain ⟨c, l, other, ends, asks, these⟩ := ih _ life current' running' numbers'
      have unfold : copyAll maxEmitted carriedFrom (((rowsOf life log).length, attempt, session) :: rest) log
          = copyAll maxEmitted carriedFrom rest (log ++ [.emitted life (rowsOf life log).length attempt session carriedFrom]) := by
        simp only [copyAll, List.foldl_cons, step]
      rw [unfold]
      refine ⟨c, by rw [l]; simp [lives], fun o apart => ?_, fun o => ?_, fun o => ?_, ?_⟩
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
        refine ⟨current, rfl, fun _ _ => rfl, fun _ => rfl, fun _ => rfl, ?_⟩
        have : cap - (rowsOf life log).length = 0 := by omega
        simp [roomFor, this]

/-! ## A carry -/

/-- The life a carry begins is numbered as `begin` numbers it: by the lives that began before it. -/
theorem carry_life (maxEmitted : Option Nat) (fingerprint : String) (log : List EmittedRow) :
    (carry maxEmitted fingerprint log).2 = (begin fingerprint log).2 := rfl

/-- A carry of a log in which no life began is a begin. -/
theorem carry_unbegun (maxEmitted : Option Nat) (fingerprint : String) (log : List EmittedRow)
    (none_ : currentLife log = none) : carry maxEmitted fingerprint log = begin fingerprint log := by
  simp [carry, told, none_, begin]

/-- The life a carry begins is the current life, with the fingerprint given; the lives that began
are one more. -/
theorem carry_current {capOf askCapOf : Nat → Option Nat} {log : List EmittedRow} (h : Reachable capOf askCapOf log)
    (maxEmitted : Option Nat) (fingerprint : String) :
    currentLife (carry maxEmitted fingerprint log).1 = some (lives log)
      ∧ lives (carry maxEmitted fingerprint log).1 = lives log + 1
      ∧ complete (lives log) (carry maxEmitted fingerprint log).1 = false := by
  obtain ⟨noRows, noEnds, _⟩ := h.next_empty
  have numbers := h.told_numbered
  obtain ⟨c, l, _, ends, _, _⟩ := copyAll_rows maxEmitted (currentLife log) (told log) (begin fingerprint log).1 (lives log)
    (by simp [begin]) (by simp [begin, complete, endsOf, noEnds])
    (by rw [numbers]; simp [begin, rowsOf, noRows, List.range_eq_range'])
  refine ⟨by rw [carry_eq]; exact c, by rw [carry_eq]; simp only; rw [l]; simp [begin, lives], ?_⟩
  rw [carry_eq]
  simp only [complete, ends]
  simp [begin, endsOf, noEnds]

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

theorem carry_beganWith (maxEmitted : Option Nat) (fingerprint : String) (log : List EmittedRow) :
    beganWith (carry maxEmitted fingerprint log).1 = some fingerprint := by
  rw [carry_eq, copyAll_beganWith]
  simp [beganWith, begin, fingerprintAfter_append, fingerprintAfter]

/-- The carried life's first rows are the rows of the life carried from, with their numbers, their
attempts and their sessions, in order: all of them, or the first as many as the cap allows. -/
theorem carry_rows {capOf askCapOf : Nat → Option Nat} {log : List EmittedRow} (h : Reachable capOf askCapOf log)
    (maxEmitted : Option Nat) (fingerprint : String) :
    rowsOf (lives log) (carry maxEmitted fingerprint log).1
      = (told log).take (carryCount maxEmitted (told log).length) := by
  obtain ⟨noRows, noEnds, _⟩ := h.next_empty
  have numbers := h.told_numbered
  have begun : rowsOf (lives log) (begin fingerprint log).1 = [] := by simp [begin, rowsOf, noRows]
  obtain ⟨_, _, _, _, _, these⟩ := copyAll_rows maxEmitted (currentLife log) (told log) (begin fingerprint log).1 (lives log)
    (by simp [begin]) (by simp [begin, complete, endsOf, noEnds])
    (by rw [numbers, begun]; simp [List.range_eq_range'])
  rw [carry_eq]
  simp only
  rw [these, begun]
  rfl

/-- With no cap, or a cap no lower than the rows of the life carried from, the carried life's first
rows are every row of that life, in order. -/
theorem carry_rows_all {capOf askCapOf : Nat → Option Nat} {log : List EmittedRow} (h : Reachable capOf askCapOf log)
    (maxEmitted : Option Nat) (fingerprint : String)
    (fits : ∀ cap, maxEmitted = some cap → (told log).length ≤ cap) :
    rowsOf (lives log) (carry maxEmitted fingerprint log).1 = told log := by
  rw [carry_rows h]
  apply List.take_of_length_le
  cases maxEmitted with
  | none => simp [carryCount, roomFor]
  | some cap => have := fits cap rfl; simp [carryCount, roomFor]; omega

/-- A new session of the task is told the carried rows. -/
theorem carry_told {capOf askCapOf : Nat → Option Nat} {log : List EmittedRow} (h : Reachable capOf askCapOf log)
    (maxEmitted : Option Nat) (fingerprint : String) :
    told (carry maxEmitted fingerprint log).1 = (told log).take (carryCount maxEmitted (told log).length) := by
  rw [told_current _ _ (carry_current h maxEmitted fingerprint).1, carry_rows h]

/-- A carry keeps every life before it as it was: its rows and its end; it changes no question of
any life, and the carried life asks none. -/
theorem carry_kept {capOf askCapOf : Nat → Option Nat} {log : List EmittedRow} (h : Reachable capOf askCapOf log)
    (maxEmitted : Option Nat) (fingerprint : String) :
    (∀ life, life < lives log → rowsOf life (carry maxEmitted fingerprint log).1 = rowsOf life log)
      ∧ (∀ life, endsOf life (carry maxEmitted fingerprint log).1 = endsOf life log)
      ∧ (∀ life, asksOf life (carry maxEmitted fingerprint log).1 = asksOf life log)
      ∧ asksOf (lives log) (carry maxEmitted fingerprint log).1 = [] := by
  obtain ⟨noRows, noEnds, noAsks⟩ := h.next_empty
  have numbers := h.told_numbered
  obtain ⟨_, _, other, ends, asks, _⟩ := copyAll_rows maxEmitted (currentLife log) (told log) (begin fingerprint log).1 (lives log)
    (by simp [begin]) (by simp [begin, complete, endsOf, noEnds])
    (by rw [numbers]; simp [begin, rowsOf, noRows, List.range_eq_range'])
  refine ⟨fun life below => ?_, fun life => ?_, fun life => ?_, ?_⟩
  · rw [carry_eq]; simp only; rw [other life (by omega)]; simp [begin, rowsOf]
  · rw [carry_eq]; simp only; rw [ends life]; simp [begin, endsOf]
  · rw [carry_eq]; simp only; rw [asks life]; simp [begin, asksOf]
  · rw [carry_eq]; simp only; rw [asks]; simp [begin, asksOf, noAsks]

/-! ## A carry is a begin followed by emits -/

theorem Later.copies {capOf askCapOf : Nat → Option Nat} {log : List EmittedRow} (maxEmitted carriedFrom : Option Nat)
    (rows : List (Nat × Nat × String)) :
    ∀ (later : List EmittedRow) (life : Nat), Later capOf askCapOf log later → currentLife later = some life →
      capOf life = maxEmitted → Later capOf askCapOf log (copyAll maxEmitted carriedFrom rows later) := by
  induction rows with
  | nil => intro later _ h _ _; exact h
  | cons row rest ih =>
    intro later life h current cap
    simp only [Emitted.copyAll, List.foldl_cons]
    have step : Later capOf askCapOf log (Emitted.emit maxEmitted row.2.1 row.2.2 later carriedFrom).1 := by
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
theorem Later.carry {capOf askCapOf : Nat → Option Nat} {log later : List EmittedRow}
    (h : Later capOf askCapOf log later) (maxEmitted : Option Nat) (fingerprint : String)
    (cap : capOf (lives later) = maxEmitted) :
    Later capOf askCapOf log (Emitted.carry maxEmitted fingerprint later).1 := by
  rw [carry_eq]
  exact Later.copies maxEmitted (currentLife later) (told later) _ (lives later) (.begin fingerprint h) (by simp [Emitted.begin]) cap

/-- A log a carry reaches from a log reached is one reached. -/
theorem Reachable.carry {capOf askCapOf : Nat → Option Nat} {log : List EmittedRow}
    (h : Reachable capOf askCapOf log) (maxEmitted : Option Nat) (fingerprint : String)
    (cap : capOf (lives log) = maxEmitted) : Reachable capOf askCapOf (Emitted.carry maxEmitted fingerprint log).1 :=
  Later.carry h maxEmitted fingerprint cap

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
