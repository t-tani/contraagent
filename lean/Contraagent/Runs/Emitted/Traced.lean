import Contraagent.Runs.Emitted.Carry

/-!
# A carried row traces back to a row a session emitted

Of the description of a task's emitted rows: each row a carry copies names the life it came from
(`carriedFrom`), and the `began` row of each life holds the fingerprint the life began with
(`fingerprintOf`). A log is traced (`Traced`) when every row that names a life it came from names an
earlier life, which holds a row of that number, attempt and session, and the two lives began with
one fingerprint.

The begins, the emits of a session, the finishes and the questions keep a log traced, for they copy
no row (`Traced.begin`, `Traced.emit`, `Traced.finish`, `Traced.ask`); so does a carry of a log
reached, when the current life began with the fingerprint the carry begins the new life with
(`Traced.carry`), which is when the run carries (`Execution/Run.lean`'s `carries`).

So in a traced log every row of a life is the row of that number, attempt and session of a life no
later than it, where a session emitted it, and that life began with the fingerprint the first began
with (`Traced.origin`): a chain of carries goes back, life by life, to the session that emitted the
row, and every life on the way began with one fingerprint. Every life that began has a fingerprint
(`fingerprintOf_began`), so in a log reached the fingerprint is one the log holds
(`Reachable.traced_origin`).
-/

namespace Contraagent.Emitted

/-! ## Reading a log that grows -/

/-- Each row read of a life is a row of the log, with the life it came from. -/
theorem mem_of_rowsOf {life : Nat} :
    ∀ {log : List EmittedRow} {row : Nat × Nat × String}, row ∈ rowsOf life log →
      ∃ carriedFrom, EmittedRow.emitted life row.1 row.2.1 row.2.2 carriedFrom ∈ log := by
  intro log
  induction log with
  | nil => intro _ mem; cases mem
  | cons head rest ih =>
    intro row mem
    cases head with
    | emitted l seq attempt session c =>
      simp only [rowsOf, List.mem_append] at mem
      rcases mem with here | there
      · by_cases same : l = life
        · subst same
          simp only [↓reduceIte, List.mem_singleton] at here
          subst here
          exact ⟨c, List.mem_cons_self⟩
        · simp [same] at here
      · obtain ⟨c', held⟩ := ih there; exact ⟨c', List.mem_cons_of_mem _ held⟩
    | began => obtain ⟨c', held⟩ := ih mem; exact ⟨c', List.mem_cons_of_mem _ held⟩
    | ended => obtain ⟨c', held⟩ := ih mem; exact ⟨c', List.mem_cons_of_mem _ held⟩
    | asked => obtain ⟨c', held⟩ := ih mem; exact ⟨c', List.mem_cons_of_mem _ held⟩

theorem fingerprintOf_append (life : Nat) (a b : List EmittedRow) :
    fingerprintOf life (a ++ b) = (fingerprintOf life a).or (fingerprintOf life b) := by
  induction a with
  | nil => simp [fingerprintOf]
  | cons row rest ih =>
    cases row with
    | began l f => by_cases same : l = life <;> simp [fingerprintOf, same, ih]
    | emitted => simp [fingerprintOf, ih]
    | ended => simp [fingerprintOf, ih]
    | asked => simp [fingerprintOf, ih]

/-- A fingerprint of a life is one a `began` row of that life holds. -/
theorem began_of_fingerprintOf {life : Nat} {f : String} :
    ∀ {log : List EmittedRow}, fingerprintOf life log = some f → EmittedRow.began life f ∈ log := by
  intro log
  induction log with
  | nil => intro is; cases is
  | cons row rest ih =>
    intro is
    cases row with
    | began l g =>
      by_cases same : l = life
      · subst same
        simp only [fingerprintOf, ↓reduceIte, Option.some.injEq] at is
        subst is
        exact List.mem_cons_self
      · simp only [fingerprintOf, same, ↓reduceIte] at is
        exact List.mem_cons_of_mem _ (ih is)
    | emitted => exact List.mem_cons_of_mem _ (ih is)
    | ended => exact List.mem_cons_of_mem _ (ih is)
    | asked => exact List.mem_cons_of_mem _ (ih is)

/-- The fingerprint a life began with stays as rows are appended. -/
theorem fingerprintOf_kept {life : Nat} {log : List EmittedRow} {f : String} (more : List EmittedRow)
    (is : fingerprintOf life log = some f) : fingerprintOf life (log ++ more) = some f := by
  rw [fingerprintOf_append, is]; rfl

/-- A row that is not a `began` row changes no current life and no fingerprint. -/
theorem quiet_append (log : List EmittedRow) (row : EmittedRow) (quiet : ∀ l f, row ≠ .began l f) :
    currentLife (log ++ [row]) = currentLife log ∧ beganWith (log ++ [row]) = beganWith log
      ∧ ∀ life, fingerprintOf life (log ++ [row]) = fingerprintOf life log := by
  cases row with
  | began l f => exact absurd rfl (quiet l f)
  | emitted =>
    refine ⟨by simp, by simp [beganWith, fingerprintAfter_append, fingerprintAfter], fun _ => ?_⟩
    rw [fingerprintOf_append]; simp [fingerprintOf]
  | ended =>
    refine ⟨by simp, by simp [beganWith, fingerprintAfter_append, fingerprintAfter], fun _ => ?_⟩
    rw [fingerprintOf_append]; simp [fingerprintOf]
  | asked =>
    refine ⟨by simp, by simp [beganWith, fingerprintAfter_append, fingerprintAfter], fun _ => ?_⟩
    rw [fingerprintOf_append]; simp [fingerprintOf]

/-- An emit, a finish and a question leave the log as it was or append a row that is not a `began`
row. -/
theorem quiet_cases {log next : List EmittedRow}
    (cases_ : next = log ∨ ∃ row, next = log ++ [row] ∧ ∀ l f, row ≠ .began l f) :
    currentLife next = currentLife log ∧ beganWith next = beganWith log
      ∧ ∀ life, fingerprintOf life next = fingerprintOf life log := by
  rcases cases_ with same | ⟨row, is, quiet⟩
  · subst same; exact ⟨rfl, rfl, fun _ => rfl⟩
  · subst is; exact quiet_append log row quiet

theorem emit_quiet (maxEmitted : Option Nat) (attempt : Nat) (session : String) (log : List EmittedRow)
    (carriedFrom : Option Nat) :
    (emit maxEmitted attempt session log carriedFrom).1 = log
      ∨ ∃ row, (emit maxEmitted attempt session log carriedFrom).1 = log ++ [row] ∧ ∀ l f, row ≠ .began l f := by
  rcases emit_log maxEmitted attempt session log carriedFrom with same | ⟨_, _, _, _, is⟩
  · exact .inl same
  · exact .inr ⟨.emitted _ _ _ _ _, by rw [is], fun _ _ => nofun⟩

theorem finish_quiet (log : List EmittedRow) :
    finish log = log ∨ ∃ row, finish log = log ++ [row] ∧ ∀ l f, row ≠ .began l f := by
  rcases finish_log log with same | ⟨_, _, _, is⟩
  · exact .inl same
  · exact .inr ⟨.ended _ _, is, fun _ _ => nofun⟩

theorem ask_quiet (maxEmitted : Option Nat) (attempt : Nat) (session : String) (same : Nat → Bool) (log : List EmittedRow) :
    (ask maxEmitted attempt session same log).1 = log
      ∨ ∃ row, (ask maxEmitted attempt session same log).1 = log ++ [row] ∧ ∀ l f, row ≠ .began l f := by
  rcases ask_log maxEmitted attempt session same log with kept | ⟨_, _, _, _, _, is⟩
  · exact .inl kept
  · exact .inr ⟨.asked _ _ _ _, by rw [is], fun _ _ => nofun⟩

/-! ## The fingerprints of a log reached -/

/-- In a log reached, a life that a begin would begin, one after the current life, has no
fingerprint. -/
theorem Reachable.fingerprintOf_after {capOf : Nat → Option Nat} {log : List EmittedRow}
    (h : Reachable capOf log) {life : Nat} (opens : begins life log = true) : fingerprintOf life log = none := by
  cases is : fingerprintOf life log with
  | none => rfl
  | some f =>
    obtain ⟨now, at_, past⟩ := h.below _ (began_of_fingerprintOf is)
    simp only [begins, at_, Option.all_some, decide_eq_true_eq] at opens
    simp [EmittedRow.life] at past
    omega

/-- In a log reached, the current life began with the fingerprint `beganWith` gives. -/
theorem Reachable.fingerprintOf_current {capOf : Nat → Option Nat} {log : List EmittedRow}
    (h : Reachable capOf log) : ∀ life, currentLife log = some life → fingerprintOf life log = beganWith log := by
  induction h with
  | now => intro _ none_; cases none_
  | @begin later fingerprint life' reached ih =>
    intro life current
    rcases begin_log fingerprint life' later with same | ⟨opens, is⟩
    · rw [same] at current ⊢; exact ih life current
    · rw [is] at current ⊢
      simp only [currentLife_began, Option.some.injEq] at current
      subst current
      rw [fingerprintOf_append, Emitted.Reachable.fingerprintOf_after reached opens]
      simp [fingerprintOf, beganWith, fingerprintAfter_append, fingerprintAfter]
  | @emit later carriedFrom attempt session _ ih =>
    obtain ⟨c, b, f⟩ := quiet_cases (emit_quiet ((currentLife later).bind capOf) attempt session later carriedFrom)
    intro life current
    rw [c] at current
    rw [f, b]; exact ih life current
  | @finish later _ ih =>
    obtain ⟨c, b, f⟩ := quiet_cases (finish_quiet later)
    intro life current
    rw [c] at current
    rw [f, b]; exact ih life current
  | @ask later attempt session same _ ih =>
    obtain ⟨c, b, f⟩ := quiet_cases (ask_quiet ((currentLife later).bind capOf) attempt session same later)
    intro life current
    rw [c] at current
    rw [f, b]; exact ih life current

/-- Every life that began has a fingerprint, the one its first `began` row holds. -/
theorem fingerprintOf_began {log : List EmittedRow} {life : Nat} {f : String} (began : EmittedRow.began life f ∈ log) :
    ∃ f', fingerprintOf life log = some f' := by
  induction log with
  | nil => cases began
  | cons row rest ih =>
    cases row with
    | began l g =>
      by_cases same : l = life
      · exact ⟨g, by simp [fingerprintOf, same]⟩
      · have there : EmittedRow.began life f ∈ rest := by
          rcases List.mem_cons.mp began with here | there
          · cases here; exact absurd rfl same
          · exact there
        simpa [fingerprintOf, same] using ih there
    | emitted => simpa [fingerprintOf] using ih (by simpa using began)
    | ended => simpa [fingerprintOf] using ih (by simpa using began)
    | asked => simpa [fingerprintOf] using ih (by simpa using began)

/-! ## Traced logs -/

/-- Whether the rows a carry copied trace back: every emitted row of a life `L` that names the life
`src` it came from names an earlier life, which holds a row of that number, attempt and session, and
the two lives began with one fingerprint. -/
def Traced (log : List EmittedRow) : Prop :=
  ∀ L i a ss src, EmittedRow.emitted L i a ss (some src) ∈ log →
    src < L ∧ (i, a, ss) ∈ rowsOf src log ∧ ∃ f, fingerprintOf L log = some f ∧ fingerprintOf src log = some f

/-- Rows appended keep a log traced, when each row among them that names a life it came from traces
back in the longer log. -/
theorem Traced.grow {log : List EmittedRow} (t : Traced log) (more : List EmittedRow)
    (new : ∀ L i a ss src, EmittedRow.emitted L i a ss (some src) ∈ more →
      src < L ∧ (i, a, ss) ∈ rowsOf src (log ++ more)
        ∧ ∃ f, fingerprintOf L (log ++ more) = some f ∧ fingerprintOf src (log ++ more) = some f) :
    Traced (log ++ more) := by
  intro L i a ss src mem
  rcases List.mem_append.mp mem with old | added
  · obtain ⟨below, held, f, fL, fs⟩ := t L i a ss src old
    exact ⟨below, by rw [rowsOf_append]; exact List.mem_append_left _ held, f, fingerprintOf_kept more fL,
      fingerprintOf_kept more fs⟩
  · exact new L i a ss src added

/-- Rows appended none of which names a life it came from keep a log traced. -/
theorem Traced.quiet {log : List EmittedRow} (t : Traced log) (more : List EmittedRow)
    (uncopied : ∀ L i a ss src, EmittedRow.emitted L i a ss (some src) ∉ more) : Traced (log ++ more) :=
  t.grow more fun L i a ss src mem => absurd mem (uncopied L i a ss src)

theorem Traced.begin {log : List EmittedRow} (t : Traced log) (fingerprint : String) (life : Nat) :
    Traced (begin fingerprint life log) := by
  rcases begin_log fingerprint life log with same | ⟨_, is⟩
  · rw [same]; exact t
  · rw [is]; exact t.quiet _ fun _ _ _ _ _ mem => by simp at mem

theorem Traced.emit {log : List EmittedRow} (t : Traced log) (maxEmitted : Option Nat) (attempt : Nat)
    (session : String) : Traced (emit maxEmitted attempt session log).1 := by
  rcases emit_log maxEmitted attempt session log with same | ⟨_, _, _, _, is⟩
  · rw [same]; exact t
  · rw [is]; exact t.quiet _ fun _ _ _ _ _ mem => by simp at mem

theorem Traced.finish {log : List EmittedRow} (t : Traced log) : Traced (finish log) := by
  rcases finish_log log with same | ⟨_, _, _, is⟩
  · rw [same]; exact t
  · rw [is]; exact t.quiet _ fun _ _ _ _ _ mem => by simp at mem

theorem Traced.ask {log : List EmittedRow} (t : Traced log) (maxEmitted : Option Nat) (attempt : Nat) (session : String)
    (same : Nat → Bool) : Traced (ask maxEmitted attempt session same log).1 := by
  rcases ask_log maxEmitted attempt session same log with kept | ⟨_, _, _, _, _, is⟩
  · rw [kept]; exact t
  · rw [is]; exact t.quiet _ fun _ _ _ _ _ mem => by simp at mem

/-- The copies append emitted rows of the current life, each with the life given. -/
theorem copyAll_into (maxEmitted carriedFrom : Option Nat) (rows : List (Nat × Nat × String)) :
    ∀ (log : List EmittedRow) (life : Nat), currentLife log = some life →
      ∃ more, copyAll maxEmitted carriedFrom rows log = log ++ more
        ∧ ∀ row ∈ more, ∃ seq attempt session, row = .emitted life seq attempt session carriedFrom := by
  induction rows with
  | nil => intro log _ _; exact ⟨[], by simp [copyAll], fun _ mem => nomatch mem⟩
  | cons row rest ih =>
    intro log life current
    have unfold : copyAll maxEmitted carriedFrom (row :: rest) log
        = copyAll maxEmitted carriedFrom rest (emit maxEmitted row.2.1 row.2.2 log carriedFrom).1 := rfl
    rw [unfold]
    rcases emit_log maxEmitted row.2.1 row.2.2 log carriedFrom with same | ⟨into, now, _, _, is⟩
    · obtain ⟨more, grown, only⟩ := ih (emit maxEmitted row.2.1 row.2.2 log carriedFrom).1 life
        (by rw [same]; exact current)
      exact ⟨more, by rw [grown, same], only⟩
    · rw [current] at now
      cases now
      obtain ⟨more, grown, only⟩ := ih (emit maxEmitted row.2.1 row.2.2 log carriedFrom).1 life
        (by rw [is]; simpa using current)
      refine ⟨.emitted life (rowsOf life log).length row.2.1 row.2.2 carriedFrom :: more, by rw [grown, is]; simp,
        fun r mem => ?_⟩
      rcases List.mem_cons.mp mem with here | there
      · exact ⟨_, _, _, here⟩
      · exact only r there

/-- A carry of a log reached keeps it traced, when the current life began with the fingerprint the
carry begins the new life with: each copy names the life that was current, an earlier one, which
holds the row copied, and the two lives began with that fingerprint. -/
theorem Traced.carry {capOf : Nat → Option Nat} {log : List EmittedRow} (h : Reachable capOf log)
    (t : Traced log) (maxEmitted : Option Nat) (fingerprint : String) (life : Nat)
    (began : beganWith log = some fingerprint) : Traced (carry maxEmitted fingerprint life log) := by
  by_cases stays : begins life log = false
  · rw [carry_stays _ _ _ _ stays]; exact t
  have opens : begins life log = true := by simpa using stays
  cases current : currentLife log with
  | none =>
    rw [carry_unbegun maxEmitted fingerprint life log current]
    exact t.begin fingerprint life
  | some src =>
    have srcBelow : src < life := by simpa [begins, current] using opens
    have fsrc : fingerprintOf src log = some fingerprint := by rw [h.fingerprintOf_current src current, began]
    obtain ⟨more, is, only⟩ := copyAll_into maxEmitted (some src) (told log) (log ++ [.began life fingerprint])
      life (by simp)
    have whole : Emitted.carry maxEmitted fingerprint life log = log ++ (.began life fingerprint :: more) := by
      rw [carry_opens _ _ _ _ opens, current, is]; simp
    have rows := carry_rows h maxEmitted fingerprint opens
    rw [whole] at rows ⊢
    refine t.grow _ fun L i a ss src' mem => ?_
    rcases List.mem_cons.mp mem with here | there
    · cases here
    · obtain ⟨n, a', ss', its⟩ := only _ there
      simp only [EmittedRow.emitted.injEq, Option.some.injEq] at its
      obtain ⟨rfl, rfl, rfl, rfl, rfl⟩ := its
      refine ⟨srcBelow, ?_, fingerprint, ?_, fingerprintOf_kept _ fsrc⟩
      · have inL : (i, a, ss) ∈ rowsOf L (log ++ .began L fingerprint :: more) :=
          mem_rowsOf (List.mem_append_right _ (List.mem_cons_of_mem _ there))
        rw [rows] at inL
        have told := List.mem_of_mem_take inL
        rw [told_current log _ current] at told
        rw [rowsOf_append]
        exact List.mem_append_left _ told
      · rw [fingerprintOf_append, h.fingerprintOf_after opens]
        simp [fingerprintOf]

/-! ## Where a row comes from -/

/-- In a traced log, every emitted row of a life `L` is the row of that number, attempt and session of
a life `L' ≤ L` where a session emitted it, with no life it came from, and `L'` began with the
fingerprint `L` began with. By well-founded induction over the lives: a copy names an earlier life. -/
theorem Traced.origin {log : List EmittedRow} (t : Traced log) :
    ∀ L i a ss carriedFrom, EmittedRow.emitted L i a ss carriedFrom ∈ log →
      ∃ L', L' ≤ L ∧ EmittedRow.emitted L' i a ss none ∈ log ∧ fingerprintOf L' log = fingerprintOf L log := by
  intro L
  induction L using Nat.strongRecOn with
  | ind L ih =>
    intro i a ss c mem
    cases c with
    | none => exact ⟨L, Nat.le_refl L, mem, rfl⟩
    | some src =>
      obtain ⟨below, held, f, fL, fs⟩ := t L i a ss src mem
      obtain ⟨c', mem'⟩ := mem_of_rowsOf held
      obtain ⟨L', le, there, same⟩ := ih src below i a ss c' mem'
      exact ⟨L', by omega, there, by rw [same, fs, fL]⟩

/-- In a traced log reached, every row read of a life `L` is the row of that number, attempt and session
of a life `L' ≤ L` where a session emitted it, and both lives began with one fingerprint, which a
`began` row of each holds. -/
theorem Reachable.traced_origin {capOf : Nat → Option Nat} {log : List EmittedRow}
    (h : Reachable capOf log) (t : Traced log) {L i a : Nat} {ss : String}
    (held : (i, a, ss) ∈ rowsOf L log) :
    ∃ L', L' ≤ L ∧ EmittedRow.emitted L' i a ss none ∈ log
      ∧ ∃ f, fingerprintOf L' log = some f ∧ fingerprintOf L log = some f := by
  obtain ⟨c, mem⟩ := mem_of_rowsOf held
  obtain ⟨L', le, there, same⟩ := t.origin L i a ss c mem
  obtain ⟨pre, post, split⟩ := List.append_of_mem mem
  rcases lifeAfter_some pre none L (h.emitted_current split) with none_ | ⟨began, held'⟩
  · cases none_
  · obtain ⟨f, is⟩ := fingerprintOf_began (by rw [split]; exact List.mem_append_left _ held' : EmittedRow.began L began ∈ log)
    exact ⟨L', le, there, f, by rw [same, is], is⟩

/-- info: 'Contraagent.Emitted.Reachable.traced_origin' depends on axioms: [propext, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.traced_origin

end Contraagent.Emitted
