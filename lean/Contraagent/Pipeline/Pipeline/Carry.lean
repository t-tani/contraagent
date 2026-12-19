import Contraagent.Pipeline.Pipeline.Arrivals
import Contraagent.Pipeline.Pipeline.Unbegun
import Contraagent.Pipeline.Pipeline.OneLife
import Contraagent.Execution.Run.Carry

/-!
# A task goes on from the rows of its cut life

As a task first starts in an invocation, the run begins a life of its emitted rows; it carries the
current life of the key's log into it when the task's `on_resume` is `keep` and that life began with
the fingerprint the task starts with (`carries`, `beginLife`, `handle_keep_carries`).

A carry happens only then (`handle_carries`), and only of a life that an earlier invocation began:
a life the current invocation began that the carry could see is one a failed begin wrote, which
holds no row, so the rows a carry copies are rows of the log as the invocation began
(`carried_earlier`). How that life ended, cut, deferred, failed or cancelled, and what it was
handed do not count.

When the begin opens a new life, the life the task's notices log holds being after the current life
of its emitted rows log (`Emitted.begins`), the carried rows are the first rows of the life the run
began, with their numbers, attempts and sessions, in order; the poll gives the driver the rows of that life from 0, so the carried ones
first, each once, and the first session of the task is told them (`handle_carry_rows`). A task whose
`on_resume` is `startOver` or `runAgain` gets none of them: it starts over, in a life with no row
(`handle_starts_over`).

In every state an invocation reaches, each carried row is the row of that number of the life it
came from, which stays in the log as it was (`Reachable.carried`). The run marks a row by the life
it was first emitted in, following each copy back to the row it copied (`Emitted.firstLife`,
`Emitted.firstLife_copy`), so the record of an `Arrivals` marks a carried row as every later
invocation marks it, whether it carries the row again or skips the task. So an `Arrivals` that
follows its record, at a place where the record names a carried row with that life, takes that row at
that place once the driver was given it (`Reachable.reads_carried`): a
resume that follows its record gives the flow code the rows of a cut life again, at the same places.
It waits for a carried row only while the row was not given and the task's result was not, and
the row is then one of the life that began in the invocation, which the poll gives
(`Reachable.carried_waits`): the merge never waits on a row that will not come.
-/

namespace Contraagent

variable {cause : CancelCause}

/-- A log whose current life began with a fingerprint has a current life. -/
theorem Emitted.fingerprintAfter_life :
    ∀ (log : List EmittedRow) (life : Option Nat) (fingerprint : Option String),
      (fingerprint.isSome → life.isSome) → (Emitted.fingerprintAfter fingerprint log).isSome →
        (Emitted.lifeAfter life log).isSome := by
  intro log
  induction log with
  | nil => intro _ _ both has; exact both has
  | cons head rest ih =>
    intro life fingerprint both has
    cases head with
    | began l f => exact ih (some l) (some f) (fun _ => rfl) has
    | emitted => exact ih life fingerprint both has
    | ended => exact ih life fingerprint both has
    | asked => exact ih life fingerprint both has

theorem Emitted.beganWith_life {log : List EmittedRow} {fingerprint : String}
    (began : Emitted.beganWith log = some fingerprint) : ∃ life, Emitted.currentLife log = some life := by
  have := Emitted.fingerprintAfter_life log none none (fun none_ => nomatch none_) (by
    unfold Emitted.beganWith at began; rw [began]; rfl)
  cases current : Emitted.currentLife log with
  | none => unfold Emitted.currentLife at current; rw [current] at this; cases this
  | some life => exact ⟨life, rfl⟩

/-- Rows each of which is a `began` row hold no emitted row. -/
theorem Emitted.rowsOf_opened (life : Nat) :
    ∀ rows : List EmittedRow, (∀ row ∈ rows, ∃ l f, row = .began l f) → Emitted.rowsOf life rows = [] := by
  intro rows
  induction rows with
  | nil => intro _; rfl
  | cons head rest ih =>
    intro only
    obtain ⟨l, f, is⟩ := only head List.mem_cons_self
    subst is
    exact ih fun row mem => only row (List.mem_cons_of_mem _ mem)

namespace PipelineState

/-- The emitted rows logs of the run, each one the begins, the emits, the finishes and the
questions reach. -/
def EmittedReach (cfg : PipelineConfig) (s : PipelineState) : Prop :=
  ∀ key, Emitted.Reachable (fun _ => cfg.maxEmitted key) (s.emittedOf cfg key)

theorem Reachable.emittedReach {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) : EmittedReach cfg s := h.components.emitted

/-! ## The start that carries -/

theorem beginLife_emittedOf {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (task : Task) (key : Key) :
    (s.beginLife cfg task).emittedOf cfg key
      = if key = task.key then beginRows (cfg.maxEmitted task.key) task (Notices.life (s.noticesOf cfg task.key))
          (s.emittedOf cfg task.key) else s.emittedOf cfg key :=
  emittedOf_change ended cfg task.key key _ (beginRows_prefix _ task _)

theorem beginLife_polled (cfg : PipelineConfig) (s : PipelineState) (task : Task) (key : Key) :
    (s.beginLife cfg task).polled.lookup key = if key = task.key then some 0 else s.polled.lookup key :=
  lookup_set _ _ _ _

/-- What the start of a task changes of the emitted rows, of `polled` and of what the run carried:
when the key's life began in the invocation, nothing; when the begin fails, a `began` row at most;
otherwise the life the run begins (`beginLife`). -/
theorem handle_start_cases (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (task : Task)
    (attempt running slots : Nat) :
    ((handle cfg env s (.start task attempt running slots)).carried = s.carried
        ∧ (handle cfg env s (.start task attempt running slots)).polled = s.polled
        ∧ ((handle cfg env s (.start task attempt running slots)).emitted = s.emitted
          ∨ ((handle cfg env s (.start task attempt running slots)).emitted
            = (s.withEmitted cfg task.key
              (Emitted.begin task.fingerprint (Notices.life (s.noticesOf cfg task.key)))).emitted
            ∧ s.unbegun cfg task.key = true))
        ∧ (s.unbegun cfg task.key = false ∨ env.beginFails task.key = true))
      ∨ ((handle cfg env s (.start task attempt running slots)).carried = (s.beginLife cfg task).carried
        ∧ (handle cfg env s (.start task attempt running slots)).polled = (s.beginLife cfg task).polled
        ∧ (handle cfg env s (.start task attempt running slots)).emitted = (s.beginLife cfg task).emitted
        ∧ s.unbegun cfg task.key = true ∧ env.beginFails task.key = false) := by
  simp only [handle]
  split
  · rename_i failed
    simp only [Bool.and_eq_true] at failed
    split
    · exact .inl ⟨rfl, rfl, .inr ⟨rfl, failed.1⟩, .inr failed.2⟩
    · exact .inl ⟨rfl, rfl, .inl rfl, .inr failed.2⟩
  · rename_i ok
    split
    · rename_i un
      simp only [un, Bool.true_and, Bool.not_eq_true] at ok
      exact .inr ⟨rfl, rfl, rfl, un, ok⟩
    · rename_i un
      exact .inl ⟨rfl, rfl, .inl rfl, .inl (by simpa using un)⟩

theorem cons_ne_self {α : Type} (entries : List α) (entry : α) : entries ≠ entry :: entries := by
  intro is
  have := congrArg List.length is
  simp at this

/-- A carry happens only when its conditions hold. When the start of a task adds an entry to what the
run carried: the key's life of emitted rows had not begun in the invocation and the begin did not
fail; the task's `on_resume` is `keep`; and the current life of the key's log began with the
fingerprint the task starts with, the life the entry names as the one carried from. -/
theorem handle_carries {cfg : PipelineConfig} {env : PipelineEnv} {s : PipelineState} {task : Task}
    {attempt running slots : Nat} {entry : Key × Nat × Nat}
    (carried : (handle cfg env s (.start task attempt running slots)).carried = entry :: s.carried) :
    s.unbegun cfg task.key = true ∧ env.beginFails task.key = false
      ∧ task.onResume = .keep
      ∧ Emitted.beganWith (s.emittedOf cfg task.key) = some task.fingerprint
      ∧ entry.1 = task.key ∧ Emitted.currentLife (s.emittedOf cfg task.key) = some entry.2.1 := by
  rcases handle_start_cases cfg env s task attempt running slots with ⟨same, _⟩ | ⟨is, _, _, un, fails⟩
  · exact absurd (same.symm.trans carried) (cons_ne_self _ _)
  · rw [is] at carried
    unfold beginLife at carried
    dsimp only at carried
    split at carried
    · rename_i holds
      obtain ⟨keep, began⟩ := carries_holds holds
      obtain ⟨life, current⟩ := Emitted.beganWith_life began
      obtain ⟨first, _⟩ := List.cons.inj carried
      subst first
      exact ⟨un, fails, keep, began, rfl, by rw [current]; rfl⟩
    · exact absurd carried (cons_ne_self _ _)

/-- After `began` rows only, the current life of a log the changes reach is at least the one before
them. -/
theorem current_after_opened {capOf : Nat → Option Nat} {whole : List EmittedRow}
    (reach : Emitted.Reachable capOf whole) :
    ∀ (init b post : List EmittedRow) {c₀ : Nat}, Emitted.currentLife b = some c₀ → Opened init →
      whole = b ++ init ++ post → ∃ c, Emitted.currentLife (b ++ init) = some c ∧ c₀ ≤ c := by
  intro init
  induction init with
  | nil => intro b post c₀ cur _ _; exact ⟨c₀, by simpa using cur, Nat.le_refl _⟩
  | cons x rest ih =>
    intro b post c₀ cur only split
    obtain ⟨l, f, rfl⟩ := only x (by simp)
    have after := reach.began_after (pre := b) (post := rest ++ post) (life := l) (fingerprint := f)
      (by rw [split]; simp)
    rw [cur] at after
    simp only [Option.all_some, decide_eq_true_eq] at after
    obtain ⟨c, at_, le⟩ := ih (b ++ [.began l f]) post (Emitted.currentLife_began _ _ _)
      (fun row mem => only row (by simp [mem])) (by rw [split]; simp)
    exact ⟨c, by simpa using at_, by omega⟩

/-- The rows a carry copies are rows of the log as the invocation began. Of a key whose life has not
begun in the current invocation, when the current life of its log holds rows: the log is the one the
invocation began with, and its current life is the one that log's current life, which an earlier
invocation began. A life the current invocation began whose `began` row a failed begin wrote holds
no row. -/
theorem carried_earlier {cfg : PipelineConfig} {began s : PipelineState} (unrun : UnrunAll cfg began s)
    (reach : EmittedReach cfg s) (reach₀ : EmittedReach cfg began) {key : Key} (unbegun : s.unbegun cfg key = true)
    (rows : Emitted.told (s.emittedOf cfg key) ≠ []) :
    s.emittedOf cfg key = began.emittedOf cfg key
      ∧ ∃ life, Emitted.currentLife (s.emittedOf cfg key) = some life
        ∧ Emitted.currentLife (began.emittedOf cfg key) = some life := by
  obtain ⟨⟨opened, em, only⟩, _⟩ := unrun key unbegun
  cases current : Emitted.currentLife (s.emittedOf cfg key) with
  | none => simp [Emitted.told, current] at rows
  | some life =>
    have told := Emitted.told_current _ _ current
    by_cases empty : opened = []
    · subst empty
      rw [List.append_nil] at em
      exact ⟨em, life, rfl, by rw [← em]; exact current⟩
    · exfalso
      obtain ⟨init, last, rfl⟩ : ∃ init last, opened = init ++ [last] :=
        ⟨opened.dropLast, opened.getLast empty, (List.dropLast_concat_getLast empty).symm⟩
      obtain ⟨l, f, lastIs⟩ := only last (by simp)
      subst lastIs
      have onlyInit : Opened init := fun row mem => only row (by simp [mem])
      have split : s.emittedOf cfg key = (began.emittedOf cfg key ++ init) ++ .began l f :: [] := by
        rw [em]; simp
      have now : Emitted.currentLife (s.emittedOf cfg key) = some l := by
        rw [split]; exact Emitted.currentLife_began _ _ _
      rw [current] at now
      cases now
      have after := (reach key).began_after split
      -- Every row of the log the invocation began with names a life before `life`.
      have before : ∀ row ∈ began.emittedOf cfg key, row.life ≠ life := by
        intro row mem same
        obtain ⟨c₀, cur₀, le₀⟩ := (reach₀ key).below row mem
        obtain ⟨c, at_, le⟩ := current_after_opened (reach key) init (began.emittedOf cfg key) [.began life f] cur₀
          onlyInit (by rw [split])
        rw [at_] at after
        simp only [Option.all_some, decide_eq_true_eq] at after
        omega
      have none_ : Emitted.rowsOf life (s.emittedOf cfg key) = [] := by
        rw [em, Emitted.rowsOf_append, Emitted.rowsOf_append, Emitted.rowsOf_opened life init onlyInit]
        have old := (Emitted.none_of_life life (began.emittedOf cfg key) before).1
        simp [old, Emitted.rowsOf]
      rw [told, none_] at rows
      exact rows rfl

/-- The rows of the life a carrying start begins. When the start of a task adds an entry to what the
run carried, in a run whose emitted rows logs are the ones the changes reach and whose key's logs
name its lives as a run's do (`LifeNamed`), its notices log open as a start finds it: the key has its entry in
`polled` at 0, so the poll gives the driver the rows of the life from 0, each once, in order (`poll`);
the life the run began is the current one, and its rows are the rows of the life the entry names, the
first of them as many as the cap allows, with their numbers, their attempts and their sessions, in
order; the first session of the task is told them (`told`); the entry and `carriedOf` count them.
When the life a failed begin of the invocation wrote goes on (`start_fresh`), the life the entry names
is that one, which holds no row: nothing is copied, told or counted. -/
theorem handle_carry_rows {cfg : PipelineConfig} {env : PipelineEnv} {s : PipelineState} {task : Task}
    {attempt running slots : Nat} {entry : Key × Nat × Nat} (ended : s.LogsEnded) (reach : EmittedReach cfg s)
    (named : LifeNamed cfg s task.key) (opened : Notices.closed (s.noticesOf cfg task.key) = false)
    (carried : (handle cfg env s (.start task attempt running slots)).carried = entry :: s.carried) :
    (handle cfg env s (.start task attempt running slots)).polled.lookup task.key = some 0
      ∧ Emitted.currentLife ((handle cfg env s (.start task attempt running slots)).emittedOf cfg task.key)
        = some (Notices.life (s.noticesOf cfg task.key))
      ∧ Emitted.rowsOf (Notices.life (s.noticesOf cfg task.key))
          ((handle cfg env s (.start task attempt running slots)).emittedOf cfg task.key)
        = (Emitted.rowsOf entry.2.1 (s.emittedOf cfg task.key)).take
          (Emitted.carryCount (cfg.maxEmitted task.key) (Emitted.rowsOf entry.2.1 (s.emittedOf cfg task.key)).length)
      ∧ Emitted.told ((handle cfg env s (.start task attempt running slots)).emittedOf cfg task.key)
        = (Emitted.rowsOf entry.2.1 (s.emittedOf cfg task.key)).take
          (Emitted.carryCount (cfg.maxEmitted task.key) (Emitted.rowsOf entry.2.1 (s.emittedOf cfg task.key)).length)
      ∧ entry.2.2 = ((Emitted.rowsOf entry.2.1 (s.emittedOf cfg task.key)).take
          (Emitted.carryCount (cfg.maxEmitted task.key) (Emitted.rowsOf entry.2.1 (s.emittedOf cfg task.key)).length)).length
      ∧ (handle cfg env s (.start task attempt running slots)).carriedOf task.key = entry.2.2 := by
  obtain ⟨un, fails, _, began, keyIs, current⟩ := handle_carries carried
  rcases handle_start_cases cfg env s task attempt running slots with ⟨same, _⟩ | ⟨isC, isP, isE, _, _⟩
  · exact absurd (same.symm.trans carried) (cons_ne_self _ _)
  have holds : carries task (s.emittedOf cfg task.key) = true := by
    have := carried
    rw [isC] at this
    unfold beginLife at this
    dsimp only at this
    split at this
    · assumption
    · exact absurd this (cons_ne_self _ _)
  have emitted : (handle cfg env s (.start task attempt running slots)).emittedOf cfg task.key
      = beginRows (cfg.maxEmitted task.key) task (Notices.life (s.noticesOf cfg task.key)) (s.emittedOf cfg task.key) := by
    have : (handle cfg env s (.start task attempt running slots)).emittedOf cfg task.key
        = (s.beginLife cfg task).emittedOf cfg task.key := by
      unfold emittedOf emittedLog; rw [isE]
    rw [this, beginLife_emittedOf ended]; simp
  have told : Emitted.told (s.emittedOf cfg task.key) = Emitted.rowsOf entry.2.1 (s.emittedOf cfg task.key) :=
    Emitted.told_current _ _ current
  rcases start_fresh named un opened with ⟨stays, now, none, _⟩ | opens
  -- The begin opens nothing: the life a failed begin wrote goes on, and holds no row.
  ·
    have same : (handle cfg env s (.start task attempt running slots)).emittedOf cfg task.key = s.emittedOf cfg task.key := by
      rw [emitted, beginRows_stays _ _ _ _ stays]
    have source : entry.2.1 = Notices.life (s.noticesOf cfg task.key) := by
      rw [current] at now; exact Option.some.inj now
    have entryIs : entry = (task.key, (Emitted.currentLife (s.emittedOf cfg task.key)).getD 0,
        lifeRows ((s.beginLife cfg task).emittedOf cfg task.key)) := by
      have := carried
      rw [isC] at this
      unfold beginLife at this
      dsimp only at this
      rw [ite_eq_left holds] at this
      exact (List.cons.inj this).1.symm
    have count : entry.2.2 = 0 := by
      rw [entryIs]
      simp only [beginLife_emittedOf ended, ↓reduceIte, beginRows_stays _ _ _ _ stays, lifeRows, now, none,
        List.length_nil]
    refine ⟨?_, ?_, ?_, ?_, ?_, ?_⟩
    · rw [isP, beginLife_polled]; simp
    · rw [same]; exact now
    · rw [same, source, none]; simp
    · rw [same, Emitted.told_current _ _ now, source, none]; simp
    · rw [count, source, none]; simp
    · unfold carriedOf
      rw [isP, beginLife_polled]
      simp only [↓reduceIte]
      rw [carried]
      obtain ⟨k, f, c⟩ := entry
      simp only at keyIs
      subst keyIs
      simp
  have rows := beginRows_rows (reach task.key) (cfg.maxEmitted task.key) task opens
  rw [ite_eq_left holds, told] at rows
  have shape := beginRows_shape (reach task.key) (cfg.maxEmitted task.key) task opens
  have entryIs : entry = (task.key, (Emitted.currentLife (s.emittedOf cfg task.key)).getD 0,
      lifeRows ((s.beginLife cfg task).emittedOf cfg task.key)) := by
    have := carried
    rw [isC] at this
    unfold beginLife at this
    dsimp only at this
    rw [ite_eq_left holds] at this
    exact (List.cons.inj this).1.symm
  have count : entry.2.2 = ((Emitted.rowsOf entry.2.1 (s.emittedOf cfg task.key)).take
      (Emitted.carryCount (cfg.maxEmitted task.key) (Emitted.rowsOf entry.2.1 (s.emittedOf cfg task.key)).length)).length := by
    have life := shape.1
    rw [entryIs]
    simp only [beginLife_emittedOf ended, ↓reduceIte, lifeRows, life]
    rw [rows]
    rw [current]
    rfl
  refine ⟨?_, ?_, ?_, ?_, count, ?_⟩
  · rw [isP, beginLife_polled]; simp
  · rw [emitted]; exact shape.1
  · rw [emitted]; exact rows
  · rw [emitted, Emitted.told_current _ _ shape.1]; exact rows
  · unfold carriedOf
    rw [isP, beginLife_polled]
    simp only [↓reduceIte]
    rw [carried]
    obtain ⟨k, f, c⟩ := entry
    simp only at keyIs
    subst keyIs
    simp

/-- A task that does not carry gets none of the rows of the cut life: when `carries` does not hold,
as for a task whose `on_resume` is `startOver` or `runAgain`, or one whose fingerprint differs from the
one the current life began with, the start that begins the life the key's notices log holds carries
nothing, and the task starts over: the life it begins holds no row, and its first session is told none;
of a key whose logs name its lives as a run's do (`LifeNamed`), its notices log open as a start finds
it, whether the begin opens that life or the life a failed begin of the invocation wrote goes on. -/
theorem handle_starts_over {cfg : PipelineConfig} {env : PipelineEnv} {s : PipelineState} {task : Task}
    {attempt running slots : Nat} (ended : s.LogsEnded) (reach : EmittedReach cfg s)
    (unbegun : s.unbegun cfg task.key = true) (begins : env.beginFails task.key = false)
    (named : LifeNamed cfg s task.key) (opened : Notices.closed (s.noticesOf cfg task.key) = false)
    (uncarried : carries task (s.emittedOf cfg task.key) = false) :
    (handle cfg env s (.start task attempt running slots)).carried = s.carried
      ∧ (handle cfg env s (.start task attempt running slots)).polled.lookup task.key = some 0
      ∧ Emitted.rowsOf (Notices.life (s.noticesOf cfg task.key))
          ((handle cfg env s (.start task attempt running slots)).emittedOf cfg task.key) = []
      ∧ Emitted.told ((handle cfg env s (.start task attempt running slots)).emittedOf cfg task.key) = [] := by
  rcases handle_start_cases cfg env s task attempt running slots with ⟨_, _, _, un | fails⟩ | ⟨isC, isP, isE, _, _⟩
  · rw [unbegun] at un; cases un
  · rw [begins] at fails; cases fails
  have emitted : (handle cfg env s (.start task attempt running slots)).emittedOf cfg task.key
      = beginRows (cfg.maxEmitted task.key) task (Notices.life (s.noticesOf cfg task.key)) (s.emittedOf cfg task.key) := by
    have : (handle cfg env s (.start task attempt running slots)).emittedOf cfg task.key
        = (s.beginLife cfg task).emittedOf cfg task.key := by
      unfold emittedOf emittedLog; rw [isE]
    rw [this, beginLife_emittedOf ended]; simp
  rcases start_fresh named unbegun opened with ⟨stays, now, none, told⟩ | opens
  -- The begin opens nothing: the life a failed begin wrote goes on, and holds no row.
  ·
    rw [emitted, beginRows_stays _ _ _ _ stays]
    refine ⟨?_, ?_, none, told⟩
    · rw [isC]; unfold beginLife; dsimp only; rw [ite_eq_right (by simp [uncarried])]
    · rw [isP, beginLife_polled]; simp
  have rows := beginRows_rows (reach task.key) (cfg.maxEmitted task.key) task opens
  rw [ite_eq_right (by simp [uncarried])] at rows
  have shape := beginRows_shape (reach task.key) (cfg.maxEmitted task.key) task opens
  refine ⟨?_, ?_, ?_, ?_⟩
  · rw [isC]; unfold beginLife; dsimp only; rw [ite_eq_right (by simp [uncarried])]
  · rw [isP, beginLife_polled]; simp
  · rw [emitted]; exact rows
  · rw [emitted, Emitted.told_current _ _ shape.1]; exact rows

/-- A task whose `on_resume` is `keep` goes on from the rows of its cut life. When the start of the
task begins its life of emitted rows in the invocation (its key unbegun, the begin not failing) and
the current life of the key's log began with the fingerprint the task starts with, the run carries
that life: it notes the key with that life as the one carried from. -/
theorem handle_keep_carries {cfg : PipelineConfig} {env : PipelineEnv} {s : PipelineState} {task : Task}
    {attempt running slots : Nat} (unbegun : s.unbegun cfg task.key = true) (begins : env.beginFails task.key = false)
    (keep : task.onResume = .keep) (began : Emitted.beganWith (s.emittedOf cfg task.key) = some task.fingerprint) :
    ∃ life count, Emitted.currentLife (s.emittedOf cfg task.key) = some life
      ∧ (handle cfg env s (.start task attempt running slots)).carried = (task.key, life, count) :: s.carried := by
  obtain ⟨life, current⟩ := Emitted.beganWith_life began
  rcases handle_start_cases cfg env s task attempt running slots with ⟨_, _, _, un | fails⟩ | ⟨isC, _, _, _, _⟩
  · rw [unbegun] at un; cases un
  · rw [begins] at fails; cases fails
  refine ⟨life, lifeRows ((s.beginLife cfg task).emittedOf cfg task.key), current, ?_⟩
  rw [isC]
  unfold beginLife
  dsimp only
  rw [ite_eq_left (carries_of_keep keep began), current]
  rfl

/-- The poll gives the driver the rows of a life in order, each once: of a key whose poll gave the
driver `n` rows of a life that holds more, the next poll gives the driver one row, the row numbered `n`,
and notes `n + 1`. -/
theorem poll_next {cfg : PipelineConfig} {s : PipelineState} {key : Key} {n : Nat}
    (polled : s.polled.lookup key = some n) (more : n < lifeRows (s.emittedOf cfg key))
    (due : s.askDue cfg key n = false) :
    (s.poll cfg key).polled.lookup key = some (n + 1) ∧ (s.poll cfg key).driver = s.driver.emitted key := by
  unfold PipelineState.poll
  rw [polled]
  simp only [more, due, decide_true, Bool.not_false, Bool.and_self, ↓reduceIte]
  constructor
  · simp [withPolled]
  · first | rfl | trivial

/-! ## What the run carried stays as it was -/

theorem EmittedReach.same {cfg : PipelineConfig} {s t : PipelineState} (h : EmittedReach cfg s)
    (emitted : t.emitted = s.emitted) : EmittedReach cfg t := by
  intro key
  have : t.emittedOf cfg key = s.emittedOf cfg key := by unfold emittedOf emittedLog; rw [emitted]
  rw [this]; exact h key

theorem EmittedReach.withEmitted {cfg : PipelineConfig} {s : PipelineState} (h : EmittedReach cfg s)
    (ended : s.LogsEnded) (key : Key) (change : List EmittedRow → List EmittedRow) (grows : ∀ log, log <+: change log)
    (reach : Emitted.Reachable (fun _ => cfg.maxEmitted key) (change (s.emittedOf cfg key))) :
    EmittedReach cfg (s.withEmitted cfg key change) := by
  intro other
  rw [emittedOf_change ended cfg key other change grows]
  split
  · rename_i same; subst same; exact reach
  · exact h other

theorem EmittedReach.finishLife {cfg : PipelineConfig} {s : PipelineState} (h : EmittedReach cfg s)
    (ended : s.LogsEnded) (key : Key) : EmittedReach cfg (s.finishLife cfg key) := by
  refine h.withEmitted ended key _ (finishLife_grows s key) ?_
  split
  · exact .finish (h key)
  · exact h key

theorem EmittedReach.handle {cfg : PipelineConfig} {s : PipelineState} (h : EmittedReach cfg s) (ended : s.LogsEnded)
    (env : PipelineEnv) (event : QueueEvent) : EmittedReach cfg (handle cfg env s event) := by
  cases event with
  | start task attempt running slots =>
    rcases handle_start_cases cfg env s task attempt running slots with ⟨_, _, same | began, _⟩ | ⟨_, _, isE, _, _⟩
    · exact h.same same
    · exact (h.withEmitted ended task.key _ (Emitted.begin_prefix _ _) (.begin _ _ (h task.key))).same began.1
    · exact (h.withEmitted ended task.key _ (beginRows_prefix _ task _)
        (beginRows_reachable (h task.key) _ task _ rfl)).same isE
  | ended result attempt => exact (h.finishLife ended result.task.key).same rfl
  | deferred task cause => exact (h.finishLife ended task.key).same rfl
  | asked task number => rw [handle_asked]; exact h.same rfl
  | queued => exact h.same rfl
  | result => exact h.same rfl
  | finished => exact h.same rfl
  | continued => exact h
  | duplicateKeyRefused => exact h
  | retry => exact h
  | throttle => exact h

/-- What the run carried in the current invocation stays as it was. Of each key it carried rows of,
from the life `source`, `count` rows: the key has its entry in `polled`; the current life of its log
is `source` or one after it, holds at least `count` rows, and its first `count` rows are the first `count`
rows of `source`, with their numbers, their attempts and their sessions. -/
def CarriedOk (cfg : PipelineConfig) (s : PipelineState) : Prop :=
  ∀ key source count, s.carried.lookup key = some (source, count) →
    (s.polled.lookup key).isSome = true ∧ ∃ life, Emitted.currentLife (s.emittedOf cfg key) = some life
      ∧ source ≤ life ∧ count ≤ (Emitted.rowsOf life (s.emittedOf cfg key)).length
      ∧ (Emitted.rowsOf life (s.emittedOf cfg key)).take count
        = (Emitted.rowsOf source (s.emittedOf cfg key)).take count

theorem CarriedOk.samePolled {cfg : PipelineConfig} {s t : PipelineState} (h : CarriedOk cfg s)
    (emitted : t.emitted = s.emitted) (polled : ∀ key, (t.polled.lookup key).isSome = (s.polled.lookup key).isSome)
    (carried : t.carried = s.carried) : CarriedOk cfg t := by
  intro key source count found
  have logs : t.emittedOf cfg key = s.emittedOf cfg key := by unfold emittedOf emittedLog; rw [emitted]
  rw [carried] at found
  rw [logs, polled]
  exact h key source count found

theorem CarriedOk.same {cfg : PipelineConfig} {s t : PipelineState} (h : CarriedOk cfg s)
    (emitted : t.emitted = s.emitted) (polled : t.polled = s.polled) (carried : t.carried = s.carried) :
    CarriedOk cfg t :=
  h.samePolled emitted (fun key => by rw [polled]) carried

theorem lifeAfter_unbegun (more : List EmittedRow) (none_ : ∀ l f, EmittedRow.began l f ∉ more) :
    ∀ current, Emitted.lifeAfter current more = current := by
  induction more with
  | nil => intro _; rfl
  | cons head rest ih =>
    intro current
    cases head with
    | began l f => exact absurd List.mem_cons_self (none_ l f)
    | _ => exact ih (fun l f mem => none_ l f (List.mem_cons_of_mem _ mem)) current

theorem rowsOf_other (more : List EmittedRow) (source : Nat)
    (apart : ∀ l n a ss c, EmittedRow.emitted l n a ss c ∈ more → l ≠ source) : Emitted.rowsOf source more = [] := by
  induction more with
  | nil => rfl
  | cons head rest ih =>
    have rest' := ih fun l n a ss c mem => apart l n a ss c (List.mem_cons_of_mem _ mem)
    cases head with
    | emitted l n a ss c =>
      have := apart l n a ss c List.mem_cons_self
      simp [Emitted.rowsOf, this, rest']
    | _ => simpa [Emitted.rowsOf] using rest'

/-- A change of one key's log that appends rows of the current life only, no `began` row among
them, keeps what the run carried. -/
theorem CarriedOk.grow {cfg : PipelineConfig} {s : PipelineState} (h : CarriedOk cfg s) (ended : s.LogsEnded) (key : Key)
    (change : List EmittedRow → List EmittedRow) (grows : ∀ log, log <+: change log) (more : List EmittedRow)
    (appends : change (s.emittedOf cfg key) = s.emittedOf cfg key ++ more)
    (unbegun : ∀ l f, EmittedRow.began l f ∉ more)
    (into : ∀ life, Emitted.currentLife (s.emittedOf cfg key) = some life →
      ∀ l n a ss c, EmittedRow.emitted l n a ss c ∈ more → l = life) :
    CarriedOk cfg (s.withEmitted cfg key change) := by
  intro other source count found
  obtain ⟨polled, life, current, after, within, same⟩ := h other source count found
  refine ⟨polled, ?_⟩
  rw [emittedOf_change ended cfg key other change grows]
  split
  · rename_i isKey
    subst isKey
    rw [appends]
    have current' : Emitted.currentLife (s.emittedOf cfg other ++ more) = some life := by
      unfold Emitted.currentLife at current ⊢
      rw [Emitted.lifeAfter_append, current, lifeAfter_unbegun more unbegun]
    by_cases eq : source = life
    · subst eq
      refine ⟨source, current', Nat.le_refl _, ?_, rfl⟩
      rw [Emitted.rowsOf_append, List.length_append]; omega
    have noSource : Emitted.rowsOf source more = [] :=
      rowsOf_other more source fun l n a ss c mem is => by
        have := into life current l n a ss c mem
        omega
    refine ⟨life, current', after, ?_, ?_⟩
    · rw [Emitted.rowsOf_append, List.length_append]; omega
    · rw [Emitted.rowsOf_append, Emitted.rowsOf_append, noSource, List.append_nil,
        List.take_append_of_le_length within]
      exact same
  · exact ⟨life, current, after, within, same⟩

theorem CarriedOk.emit {cfg : PipelineConfig} {s : PipelineState} (h : CarriedOk cfg s) (ended : s.LogsEnded) (key : Key)
    (cap : Option Nat) (attempt : Nat) (session : String) :
    CarriedOk cfg (s.withEmitted cfg key fun log => (Emitted.emit cap attempt session log).1) := by
  rcases Emitted.emit_log cap attempt session (s.emittedOf cfg key) with same | ⟨life, current, _, _, is⟩
  · exact h.grow ended key _ (Emitted.emit_prefix cap attempt session) [] (by rw [same]; simp)
      (fun _ _ mem => nomatch mem) fun _ _ _ _ _ _ _ mem => nomatch mem
  · refine h.grow ended key _ (Emitted.emit_prefix cap attempt session)
      [.emitted life (Emitted.rowsOf life (s.emittedOf cfg key)).length attempt session none] (by rw [is])
      (fun _ _ mem => by simp at mem) fun l' now l n a ss _ mem => ?_
    rw [current] at now
    cases now
    simp at mem
    exact mem.1

theorem CarriedOk.question {cfg : PipelineConfig} {s : PipelineState} (h : CarriedOk cfg s) (ended : s.LogsEnded)
    (key : Key) (cap : Option Nat) (attempt : Nat) (session : String) (same : Nat → Bool) :
    CarriedOk cfg (s.withEmitted cfg key fun log => (Emitted.ask cap attempt session same log).1) := by
  rcases Emitted.ask_log cap attempt session same (s.emittedOf cfg key) with kept | ⟨life, _, _, _, _, is⟩
  · exact h.grow ended key _ (Emitted.ask_prefix cap attempt session same) [] (by rw [kept]; simp)
      (fun _ _ mem => nomatch mem) fun _ _ _ _ _ _ _ mem => nomatch mem
  · exact h.grow ended key _ (Emitted.ask_prefix cap attempt session same)
      [.asked life (Emitted.asksOf life (s.emittedOf cfg key)).length attempt session] (by rw [is])
      (fun _ _ mem => by simp at mem) fun _ _ _ _ _ _ _ mem => by simp at mem

theorem CarriedOk.finishLife {cfg : PipelineConfig} {s : PipelineState} (h : CarriedOk cfg s) (ended : s.LogsEnded)
    (key : Key) : CarriedOk cfg (s.finishLife cfg key) := by
  unfold PipelineState.finishLife
  by_cases noted : (s.polled.lookup key).isSome = true
  · rcases Emitted.finish_log (s.emittedOf cfg key) with same | ⟨life, _, _, is⟩
    · exact h.grow ended key _ (finishLife_grows s key) [] (by simp [noted, same])
        (fun _ _ mem => nomatch mem) fun _ _ _ _ _ _ _ mem => nomatch mem
    · exact h.grow ended key _ (finishLife_grows s key) [.ended life (Emitted.rowsOf life (s.emittedOf cfg key)).length]
        (by simp [noted, is]) (fun _ _ mem => by simp at mem) fun _ _ _ _ _ _ _ mem => by simp at mem
  · exact h.grow ended key _ (finishLife_grows s key) [] (by simp [noted])
      (fun _ _ mem => nomatch mem) fun _ _ _ _ _ _ _ mem => nomatch mem

/-- A key whose life has not begun in the invocation carried nothing. -/
theorem CarriedOk.unpolled {cfg : PipelineConfig} {s : PipelineState} (h : CarriedOk cfg s) {key : Key}
    (unpolled : (s.polled.lookup key).isSome = false) : s.carried.lookup key = none := by
  cases found : s.carried.lookup key with
  | none => rfl
  | some entry =>
    have := (h key entry.1 entry.2 found).1
    rw [unpolled] at this; cases this

/-- A failed begin, whose `began` row reached the file, keeps what the run carried. -/
theorem CarriedOk.began {cfg : PipelineConfig} {s : PipelineState} (h : CarriedOk cfg s) (ended : s.LogsEnded)
    (key : Key) (unpolled : (s.polled.lookup key).isSome = false) (fingerprint : String) (life : Nat) :
    CarriedOk cfg (s.withEmitted cfg key (Emitted.begin fingerprint life)) := by
  intro other source count found
  by_cases same : other = key
  · subst same
    rw [show (s.withEmitted cfg other (Emitted.begin fingerprint life)).carried = s.carried from rfl,
      h.unpolled unpolled] at found
    cases found
  · obtain ⟨polled, rest⟩ := h other source count found
    refine ⟨polled, ?_⟩
    rw [emittedOf_change ended cfg key other _ (Emitted.begin_prefix _ _), ite_eq_right same]
    exact rest

/-- The life the run begins at a task's start, a carry or not, keeps what the run carried, and notes
what it carries. -/
theorem CarriedOk.beginLife {cfg : PipelineConfig} {s : PipelineState} (h : CarriedOk cfg s) (ended : s.LogsEnded)
    (reach : EmittedReach cfg s) (task : Task) (unpolled : (s.polled.lookup task.key).isSome = false) :
    CarriedOk cfg (s.beginLife cfg task) := by
  intro other source count found
  have polledIs : ((s.beginLife cfg task).polled.lookup other).isSome
      = if other = task.key then true else (s.polled.lookup other).isSome := by
    rw [beginLife_polled]; split <;> rfl
  by_cases same : other = task.key
  · subst same
    unfold PipelineState.beginLife at found
    dsimp only at found
    split at found
    · rename_i holds
      rw [List.lookup_cons_self] at found
      cases found
      have begunLog : ((s.withEmitted cfg task.key (beginRows (cfg.maxEmitted task.key)
          task (Notices.life (s.noticesOf cfg task.key)))).withPolled task.key 0).emittedOf cfg task.key
          = beginRows (cfg.maxEmitted task.key) task (Notices.life (s.noticesOf cfg task.key)) (s.emittedOf cfg task.key) := by
        show (s.withEmitted cfg task.key _).emittedOf cfg task.key = _
        rw [emittedOf_change ended cfg task.key task.key _ (beginRows_prefix _ task _)]; simp
      rw [begunLog]
      obtain ⟨_, began⟩ := carries_holds holds
      obtain ⟨source, current⟩ := Emitted.beganWith_life began
      rw [polledIs, beginLife_emittedOf ended]
      simp only [↓reduceIte, current, Option.getD_some]
      by_cases opens : Emitted.begins (Notices.life (s.noticesOf cfg task.key)) (s.emittedOf cfg task.key) = true
      · have shape := beginRows_shape (reach task.key) (cfg.maxEmitted task.key) task opens
        have rows := beginRows_rows (reach task.key) (cfg.maxEmitted task.key) task opens
        have below : source < (Notices.life (s.noticesOf cfg task.key)) := by
          unfold Emitted.begins at opens
          rw [current] at opens
          simpa using opens
        rw [ite_eq_left holds, Emitted.told_current _ _ current] at rows
        have kept := shape.2.2.2.1 source below
        have takeMin : ∀ (R : List (Nat × Nat × String)) (k : Nat), R.take (R.take k).length = R.take k := by
          intro R k
          rw [List.length_take]
          by_cases le : k ≤ R.length
          · rw [Nat.min_eq_left le]
          · rw [Nat.min_eq_right (by omega), List.take_length, List.take_of_length_le (by omega)]
        have counted : lifeRows (beginRows (cfg.maxEmitted task.key) task (Notices.life (s.noticesOf cfg task.key)) (s.emittedOf cfg task.key))
            = (Emitted.rowsOf (Notices.life (s.noticesOf cfg task.key)) (beginRows (cfg.maxEmitted task.key) task (Notices.life (s.noticesOf cfg task.key))
              (s.emittedOf cfg task.key))).length := by
          unfold lifeRows; rw [shape.1]
        rw [counted]
        refine ⟨trivial, _, shape.1, Nat.le_of_lt below, Nat.le_refl _, ?_⟩
        rw [List.take_length, kept, rows, takeMin]
      · -- A begin of the current life writes nothing: the entry names the current life itself.
        rw [beginRows_stays _ _ _ _ (by simpa using opens)]
        have counted : lifeRows (s.emittedOf cfg task.key) = (Emitted.rowsOf source (s.emittedOf cfg task.key)).length := by
          unfold lifeRows; rw [current]
        rw [counted]
        exact ⟨trivial, source, current, Nat.le_refl _, Nat.le_refl _, rfl⟩
    · rw [h.unpolled unpolled] at found
      cases found
  · have carried : (s.beginLife cfg task).carried.lookup other = s.carried.lookup other := by
      unfold PipelineState.beginLife
      dsimp only
      split
      · show List.lookup other (_ :: s.carried) = List.lookup other s.carried
        cases e : (other == task.key)
        · simp [List.lookup, e]
        · exact absurd (beq_iff_eq.mp e) same
      · rfl
    rw [carried] at found
    obtain ⟨polled, rest⟩ := h other source count found
    rw [polledIs, beginLife_emittedOf ended, ite_eq_right same, ite_eq_right same]
    exact ⟨polled, rest⟩

theorem CarriedOk.handle {cfg : PipelineConfig} {s : PipelineState} (h : CarriedOk cfg s) (ended : s.LogsEnded)
    (reach : EmittedReach cfg s) (env : PipelineEnv) (event : QueueEvent) : CarriedOk cfg (handle cfg env s event) := by
  cases event with
  | start task attempt running slots =>
    rcases handle_start_cases cfg env s task attempt running slots with ⟨isC, isP, same | began, why⟩ | ⟨isC, isP, isE, un, _⟩
    · exact h.same same isP isC
    · have unpolled : (s.polled.lookup task.key).isSome = false := by
        have un := began.2
        simp only [unbegun, Bool.and_eq_true, Option.isNone_iff_eq_none] at un
        simp [un.2]
      exact (h.began ended task.key unpolled task.fingerprint _).same began.1 isP isC
    · have unpolled : (s.polled.lookup task.key).isSome = false := by
        simp only [unbegun, Bool.and_eq_true, Option.isNone_iff_eq_none] at un
        simp [un.2]
      exact (h.beginLife ended reach task unpolled).same isE isP isC
  | ended result attempt => exact (h.finishLife ended result.task.key).same rfl rfl rfl
  | deferred task cause => exact (h.finishLife ended task.key).same rfl rfl rfl
  | asked task number => rw [handle_asked]; exact h.same rfl rfl rfl
  | queued => exact h.same rfl rfl rfl
  | result => exact h.same rfl rfl rfl
  | finished => exact h.same rfl rfl rfl
  | continued => exact h
  | duplicateKeyRefused => exact h
  | retry => exact h
  | throttle => exact h

/-- What the run carried stays as it was, with the emitted rows logs reached and every log's last line
ended, which the begin of a life reads. -/
def CarriedKept (cfg : PipelineConfig) (s : PipelineState) : Prop :=
  CarriedOk cfg s ∧ EmittedReach cfg s ∧ s.LogsEnded

theorem CarriedKept.same {cfg : PipelineConfig} {s t : PipelineState} (h : CarriedKept cfg s)
    (emitted : t.emitted = s.emitted) (notices : t.notices = s.notices)
    (polled : t.polled = s.polled) (carried : t.carried = s.carried) :
    CarriedKept cfg t :=
  ⟨h.1.same emitted polled carried, h.2.1.same emitted, h.2.2.same notices emitted⟩

theorem CarriedKept.withNotices {cfg : PipelineConfig} {s : PipelineState} (h : CarriedKept cfg s) (key : Key)
    (change : List NoticeRow → List NoticeRow) : CarriedKept cfg (s.withNotices cfg key change) :=
  ⟨h.1.same rfl rfl rfl, h.2.1.same rfl, h.2.2.withNotices cfg key change⟩

theorem CarriedKept.handle {cfg : PipelineConfig} {s : PipelineState} (h : CarriedKept cfg s) (env : PipelineEnv)
    (event : QueueEvent) : CarriedKept cfg (handle cfg env s event) :=
  ⟨h.1.handle h.2.2 h.2.1 env event, h.2.1.handle h.2.2 env event, h.2.2.handle cfg env event⟩

theorem CarriedKept.handleAll {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState), CarriedKept cfg s →
      CarriedKept cfg (events.foldl (PipelineState.handle cfg env) s) := by
  intro events
  induction events with
  | nil => intro s h; exact h
  | cons event rest ih => intro s h; exact ih _ (h.handle env event)

theorem CarriedKept.withQueue {cfg : PipelineConfig} {s : PipelineState} (h : CarriedKept cfg s) (env : PipelineEnv)
    (q : QueueState) : CarriedKept cfg (s.withQueue cfg env q) :=
  CarriedKept.handleAll env _ _ (h.same rfl rfl rfl rfl)

theorem CarriedKept.readNotices {cfg : PipelineConfig} {s : PipelineState} (h : CarriedKept cfg s) (key : Key) :
    CarriedKept cfg (s.readNotices cfg key) :=
  h.same rfl rfl rfl rfl

theorem CarriedKept.tellCancel {cfg : PipelineConfig} {s : PipelineState} (h : CarriedKept cfg s) (env : PipelineEnv)
    (key : Key) : CarriedKept cfg (s.tellCancel cfg env key) := by
  unfold PipelineState.tellCancel
  dsimp only
  split
  · exact ((h.withQueue env _).withNotices key _).readNotices key
  · exact h.withQueue env _

theorem CarriedKept.cancelTask {cfg : PipelineConfig} {s : PipelineState} (h : CarriedKept cfg s) (env : PipelineEnv)
    (key : Key) (reason : String) : CarriedKept cfg (s.cancelTask cfg env key reason cause).1 :=
  cancelTask_induct (CarriedKept cfg ·) h fun c =>
    CarriedKept.tellCancel (s := { s with cancels := c }) (h.same rfl rfl rfl rfl) env key

theorem CarriedKept.cancelEach {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), CarriedKept cfg s →
      CarriedKept cfg (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s h; exact h
  | cons key rest ih => intro s h; exact ih _ (h.cancelTask env key unawaitedReason)

theorem CarriedKept.drive {cfg : PipelineConfig} {s : PipelineState} (h : CarriedKept cfg s) (env : PipelineEnv)
    (driver : FlowDriverState) (made : List Task) : CarriedKept cfg (s.drive cfg env driver made) := by
  unfold PipelineState.drive
  dsimp only
  exact CarriedKept.cancelEach env _ _
    ((h.same (t := s.withDriver cfg env driver) rfl rfl rfl rfl).withQueue env _)

theorem CarriedKept.taskCall {cfg : PipelineConfig} {s : PipelineState} (h : CarriedKept cfg s) (env : PipelineEnv)
    (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) :
    CarriedKept cfg (s.taskCall cfg env call decl unit asked after params) := by
  unfold PipelineState.taskCall
  split
  · exact h.same rfl rfl rfl rfl
  · exact (h.same (t := { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made }) rfl rfl rfl rfl).drive
      env _ _

theorem readNotices_fields (s : PipelineState) (cfg : PipelineConfig) (key : Key) :
    (s.readNotices cfg key).emitted = s.emitted ∧ (s.readNotices cfg key).polled = s.polled
      ∧ (s.readNotices cfg key).carried = s.carried ∧ (s.readNotices cfg key).notices = s.notices :=
  ⟨rfl, rfl, rfl, rfl⟩

theorem CarriedKept.notify {cfg : PipelineConfig} {s : PipelineState} (h : CarriedKept cfg s) (key : Key)
    (id : NoticeId) (text : String) : CarriedKept cfg (s.notify cfg key id text) := by
  rcases notify_cases cfg s key id text with is | is <;> rw [is]
  · obtain ⟨e, p, c, n⟩ := readNotices_fields { s with notes := (s.notify cfg key id text).notes } cfg key
    exact h.same e n p c
  · obtain ⟨e, p, c, n⟩ := readNotices_fields { s.withNotices cfg key (fun log =>
        (Notices.notify (s.noticeLife cfg key) id text (cfg.maxNotices key) (cfg.maxLength key) log).1) with
        notes := (s.notify cfg key id text).notes } cfg key
    exact (h.withNotices key _).same e n p c

theorem CarriedKept.poll {cfg : PipelineConfig} {s : PipelineState} (h : CarriedKept cfg s) (key : Key) :
    CarriedKept cfg (s.poll cfg key) := by
  unfold PipelineState.poll
  split
  · exact h
  · rename_i count found
    split
    · refine ⟨h.1.samePolled rfl (fun other => ?_) rfl, h.2.1.same rfl, h.2.2.same rfl rfl⟩
      show (((key, count + 1) :: s.polled.filter (·.1 != key)).lookup other).isSome = _
      rw [lookup_set]
      split
      · rename_i same; subst same; rw [found]; rfl
      · rfl
    · exact h

theorem CarriedKept.emit {cfg : PipelineConfig} {s : PipelineState} (h : CarriedKept cfg s) (key : Key)
    (attempt : Nat) (session : String) :
    CarriedKept cfg (s.withEmitted cfg key fun log => (Emitted.emit (cfg.maxEmitted key) attempt session log).1) :=
  ⟨h.1.emit h.2.2 key _ attempt session,
    h.2.1.withEmitted h.2.2 key _ (Emitted.emit_prefix _ attempt session) (by
      rw [emit_capped]; exact Emitted.Later.emit attempt session (h.2.1 key)),
    h.2.2.withEmitted cfg key _⟩

theorem CarriedKept.question {cfg : PipelineConfig} {s : PipelineState} (h : CarriedKept cfg s) (key : Key)
    (attempt : Nat) (session : String) (same : Nat → Bool) :
    CarriedKept cfg (s.withEmitted cfg key fun log => (Emitted.ask (cfg.maxEmitted key) attempt session same log).1) :=
  ⟨h.1.question h.2.2 key _ attempt session same,
    h.2.1.withEmitted h.2.2 key _ (Emitted.ask_prefix _ attempt session same) (by
      rw [ask_capped]; exact Emitted.Later.ask attempt session same (h.2.1 key)),
    h.2.2.withEmitted cfg key _⟩

theorem carriedKept_asksKeep (cfg : PipelineConfig) : AsksKeep cfg (CarriedKept cfg) :=
  ⟨fun _ _ _ h => h.same rfl rfl rfl rfl, fun _ key _ _ _ h => h.withNotices key _,
    wakeAnswered_of fun _ _ _ h => h.same rfl rfl rfl rfl⟩

/-- In every state a run reaches, what the run carried in the current invocation stays as it was:
each carried row is the row of that number of the life it came from, which stays in the log. -/
theorem Reachable.carriedKept {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) : CarriedKept cfg s := by
  induction h with
  | start => exact ⟨fun _ _ _ found => (by cases found), Reachable.start.emittedReach, Reachable.start.logsEnded⟩
  | called env call decl unit asked after params _ _ _ _ ih => exact ih.taskCall env call decl unit asked after params
  | refused env call decl unit asked after params _ _ _ ih => exact ih.taskCall env call decl unit asked after params
  | createTop env _ ih => exact ih.drive env _ _
  | create env _ _ _ ih => exact ih.drive env _ _
  | wait env _ _ _ _ ih => exact ih.drive env _ _
  | give env _ ih => exact ih.drive env _ _
  | cancelled env _ _ ih => exact ih.drive env _ _
  | ended env _ _ _ ih => exact ih.drive env _ _
  | closeStuck env _ _ ih => exact ih.drive env _ _
  | endStuck env _ _ ih => exact ih.drive env _ _
  | cancelRest env _ ih => exact ih.drive env _ _
  | closeRest env _ ih => exact ih.drive env _ _
  | read env _ _ _ _ ih => exact ih.drive env _ _
  | nextItem env _ _ _ ih => exact ih.drive env _ _
  | arrivals env _ _ _ _ ih => exact ih.drive env _ _
  | addSource env _ _ _ _ ih => exact ih.drive env _ _
  | nextArrival env _ _ _ ih => exact ih.drive env _ _
  | closeArrivals env _ _ ih => exact ih.drive env _ _
  | started env _ _ _ ih => exact ih.drive env _ _
  | pass env _ ih => exact ih.withQueue env _
  | done env _ _ _ _ _ _ _ _ _ _ ih => exact ih.withQueue env _
  | giveUp env _ ih => exact ih.withQueue env _
  | take key session point _ _ _ ih => exact ih.withNotices key _
  | ask key session _ _ _ ih => exact ih.withNotices key _
  | emit key attempt session _ _ _ ih => exact ih.emit key attempt session
  | poll key _ _ _ ih => exact ih.poll key
  | personNotice key text _ ih => exact ih.withNotices key _
  | notify key id text _ ih => exact ih.notify key id text
  | reserve _ _ _ _ ih => exact ih.same rfl rfl rfl rfl
  | stop _ ih => exact ih.same rfl rfl rfl rfl
  | settle _ _ _ _ ih => exact ih.same rfl rfl rfl rfl
  | question key attempt session same _ _ _ ih => exact ih.question key attempt session same
  | pollAsk key written reached _ _ ih => exact (carriedKept_asksKeep cfg).pollAsk ih.2.2 ih key written
  | handAnswer key session life number _ _ _ ih => exact ih.withNotices key _
  | answer key number text reached ih => exact (carriedKept_asksKeep cfg).answer ih.2.2 ih key number text
  | closeAsked env ready now lost reached ih => exact (carriedKept_asksKeep cfg).closeAsked ih.2.2 ih env ready now lost
  | awaitOutcome env _ _ _ _ _ _ ih => exact ih.drive env _ _
  | @deadline _ _ s env call seconds inside _ ih =>
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact ih.drive env _ _
  | clock env _ ih => exact ih.drive env _ _
  | attach env _ ih => exact ih.drive env _ _
  | dueRecorded env _ ih => exact ih.drive env _ _
  | readNotices key _ ih => exact ih.readNotices key
  | cancelTask env key reason _ _ ih => exact ih.cancelTask env key reason
  | @resume _ _ s taken env appending prior written cuts ih =>
    refine ⟨fun _ _ _ found => ?_, (Reachable.resume (taken := taken) env appending prior written cuts).emittedReach,
      (Reachable.resume (taken := taken) env appending prior written cuts).logsEnded⟩
    rw [show (s.resume cfg env appending taken).carried = [] from rfl] at found
    cases found

/-- Each carried row is the row of that number of the life it came from. In every state a run reaches,
of a key the run carried `count` rows of from the life `source` in the current invocation: the key's
life began in the invocation and is the current one, `source` or one after it (`source` itself only
when the begin opened no new life, as after a failed begin wrote its `began` row); it holds at least
`count` rows,
so the poll gives each of them; and each row numbered below `count` is the row of that number of
`source`, with its attempt and its session, which stays in the log. -/
theorem Reachable.carried {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) {key : Key} {source count : Nat}
    (found : s.carried.lookup key = some (source, count)) :
    ∃ life, s.lifeOf cfg key = some life ∧ source ≤ life
      ∧ count ≤ lifeRows (s.emittedOf cfg key)
      ∧ ∀ n, n < count → (Emitted.rowsOf life (s.emittedOf cfg key))[n]? = (Emitted.rowsOf source (s.emittedOf cfg key))[n]? := by
  obtain ⟨polled, life, current, after, within, same⟩ := h.carriedKept.1 key source count found
  refine ⟨life, ?_, after, ?_, fun n below => ?_⟩
  · unfold lifeOf
    cases p : s.polled.lookup key with
    | none => rw [p] at polled; cases polled
    | some _ => exact current
  · unfold lifeRows; rw [current]; exact within
  · rw [← List.getElem?_take_of_lt below, same, List.getElem?_take_of_lt below]

/-! ## The recorded merge across a carried row -/

/-- The run marks a row it carried by the life the row was first emitted in, following it back from
the life it came from (`Emitted.firstLife`), and tells the driver it carried it. -/
theorem markOf_carried {cfg : PipelineConfig} {s : PipelineState} {item : ArrivalItem} {n source count : Nat}
    (notice : item.notice = none) (deadline : item.deadline = none) (ask : item.ask = none) (row : item.row = some n)
    (unskipped : s.skippedKey item.key = false) (polled : (s.polled.lookup item.key).isSome = true)
    (found : s.carried.lookup item.key = some (source, count)) (below : n < count) :
    s.markOf cfg item = some (.life (Emitted.firstLife (s.emittedOf cfg item.key) source n))
      ∧ (s.arrivalsEnv cfg).carriedRow item = true := by
  have carriedOfIs : s.carriedOf item.key = count := by
    unfold carriedOf
    cases p : s.polled.lookup item.key with
    | none => rw [p] at polled; cases polled
    | some _ => simp [found]
  have isCarried : carriedBelow s.carriedOf item = true := by
    simp [carriedBelow, row, carriedOfIs, below]
  refine ⟨?_, isCarried⟩
  unfold markOf
  rw [notice, deadline, unskipped]
  simp only [Bool.false_eq_true, ↓reduceIte]
  rw [row, ask]
  simp only [isCarried, ↓reduceIte, found, Option.map_some]

end PipelineState

/-- An `Arrivals` that follows its record, at a place where the record names a row the run carried,
takes that row at that place once the driver was given it, still following its record, when the run
marks it as the record does. -/
theorem FlowDriverState.nextArrival_carried {s : FlowDriverState} {env : ArrivalsEnv} {id : Nat} {a : Arrivals}
    (found : s.arrivalsOf id = some a) (opened : a.state = .«open») (follows : a.follows = true)
    {item : ArrivalItem} (at_ : a.oracle[a.taken.length]? = some item) (offers : s.offers a item = true)
    (carried : env.carriedRow item = true) (given : s.givenItem item = true)
    (marked : a.markAt.isSome = true ∧ env.markOf item = a.markAt) :
    (s.nextArrival env a.call id).2 = .item item := by
  have recorded : s.fromRecord env item a.markAt = true := by
    unfold FlowDriverState.fromRecord
    simp [given, carried, marked.1, marked.2]
  unfold FlowDriverState.nextArrival
  rw [found]
  simp only [bne_self_eq_false, opened, Bool.false_eq_true, ↓reduceIte, follows, Bool.not_true, at_, offers,
    recorded, Bool.and_self]

/-- A read that waits for a carried row the record names, neither available from the record nor lost
to it, waits for a row that was not given, of a task whose result was not given. -/
theorem FlowDriverState.carried_unlost {s : FlowDriverState} {env : ArrivalsEnv} {item : ArrivalItem}
    {mark : Option ArrivalMark} (notice : item.notice = none) (deadline : item.deadline = none)
    (carried : env.carriedRow item = true) (unrecorded : s.fromRecord env item mark = false)
    (unlost : s.lost env item mark = false) : s.givenItem item = false ∧ s.isDone item.key = false := by
  have point : (item.notice.isSome || item.deadline.isSome) = false := by simp [notice, deadline]
  unfold FlowDriverState.lost at unlost
  rw [point] at unlost
  simp only [Bool.false_eq_true, ↓reduceIte, carried, unrecorded, Bool.not_false, Bool.and_true,
    Bool.or_eq_false_iff] at unlost
  exact unlost

namespace PipelineState

/-- A task that started in the invocation is not skipped: of a key whose life began in the invocation,
no result of it in the queue's log is `skipped`, when the ids of the invocation do not collide. -/
theorem Reachable.polled_unskipped {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (here : (ids.map (·.id)).Nodup) {key : Key}
    (polled : (s.polled.lookup key).isSome = true) : s.skippedKey key = false := by
  obtain ⟨task, attempt, running, slots, started, its⟩ := (h.rows here).started key polled
  cases skippedIs : s.skippedKey key with
  | false => rfl
  | true =>
    unfold skippedKey at skippedIs
    obtain ⟨e, mem, is⟩ := List.any_eq_true.mp skippedIs
    cases e with
    | finished result =>
      simp only [Bool.and_eq_true, beq_iff_eq] at is
      exact (h.logOk here).skipped_unstarted mem is.2 started (its.trans is.1.symm) |>.elim
    | _ => cases is

/-- A resume that follows its record gives the flow code the rows of a cut life again, at the same
places. In every state a run reaches, when the ids of the invocation do not collide, of an `Arrivals`
that follows its record, at a place where the record names the row numbered `n` of a key, the next of
one of its sources (`offers`, flow code's determinism), when the run carried more than `n` rows of the
key from the life `source` in the current invocation, one of three. The read takes the row at that
place, still following its record: the driver was given it, and the record marks it with the life
the run marks it with, the life the row was first emitted in, followed back from `source`
(`Emitted.firstLife`); and the row is the row numbered `n` of `source`, with its attempt and
its session, the row the record's invocation gave. Or it waits for it, still following its record,
while the driver was not given the row and the task's result was not given. Or the row or the task's
result was given and the record marks the row with another life, or none: it stops following its
record there and gives its next item in the order its items arrived. -/
theorem Reachable.reads_carried {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (here : (ids.map (·.id)).Nodup) {a : Arrivals} (mem : a ∈ s.driver.arrivalsMade)
    (opened : a.state = .«open») (follows : a.follows = true) {item : ArrivalItem}
    (at_ : a.oracle[a.taken.length]? = some item) (offers : s.driver.offers a item = true)
    (notice : item.notice = none) (deadline : item.deadline = none) (ask : item.ask = none) {n source count : Nat}
    (row : item.row = some n) (carried : s.carried.lookup item.key = some (source, count)) (below : n < count) :
    ((s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).2 = .item item
        ∧ s.driver.givenItem item = true ∧ a.markAt = some (.life (Emitted.firstLife (s.emittedOf cfg item.key) source n))
        ∧ ∃ life, s.lifeOf cfg item.key = some life
          ∧ (Emitted.rowsOf life (s.emittedOf cfg item.key))[n]? = (Emitted.rowsOf source (s.emittedOf cfg item.key))[n]?)
      ∨ ((s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).2 = .waits
        ∧ s.driver.givenItem item = false ∧ s.driver.isDone item.key = false)
      ∨ (s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id = s.driver.liveNext (s.arrivalsEnv cfg) a false
        ∧ (s.driver.givenItem item = true ∨ s.driver.isDone item.key = true)
        ∧ ¬(s.driver.givenItem item = true ∧ a.markAt = some (.life (Emitted.firstLife (s.emittedOf cfg item.key) source n)))) := by
  have found := arrivalsOf_held h.components.driver.arrivalsHold.agree mem
  have polled := (h.carriedKept.1 item.key source count carried).1
  obtain ⟨mark, isCarried⟩ := markOf_carried (cfg := cfg) notice deadline ask row (h.polled_unskipped here polled)
    polled carried below
  have recordedIff : s.driver.fromRecord (s.arrivalsEnv cfg) item a.markAt = true
      ↔ s.driver.givenItem item = true ∧ a.markAt = some (.life (Emitted.firstLife (s.emittedOf cfg item.key) source n)) := by
    have envMark : (s.arrivalsEnv cfg).markOf item = some (.life (Emitted.firstLife (s.emittedOf cfg item.key) source n)) := mark
    unfold FlowDriverState.fromRecord
    rw [isCarried, envMark]
    constructor
    · intro both
      simp only [Bool.or_true, Bool.and_true, Bool.and_eq_true, beq_iff_eq] at both
      exact ⟨both.1, both.2.2.symm⟩
    · rintro ⟨given, marked⟩
      simp [given, marked]
  have unfolded : s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id
      = if s.driver.offers a item && s.driver.fromRecord (s.arrivalsEnv cfg) item a.markAt then
          (s.driver.takeItem (s.arrivalsEnv cfg) a item true, .item item)
        else if !s.driver.offers a item || s.driver.lost (s.arrivalsEnv cfg) item a.markAt then
          s.driver.liveNext (s.arrivalsEnv cfg) a false
        else (s.driver.setArrivals a.id fun b => { b with waiting := true }, .waits) := by
    unfold FlowDriverState.nextArrival
    rw [found]
    simp only [bne_self_eq_false, opened, Bool.false_eq_true, ↓reduceIte, follows, Bool.not_true, at_]
  cases recorded : s.driver.fromRecord (s.arrivalsEnv cfg) item a.markAt
  · have notBoth : ¬(s.driver.givenItem item = true ∧ a.markAt = some (.life (Emitted.firstLife (s.emittedOf cfg item.key) source n))) := fun both => by
      rw [recordedIff.mpr both] at recorded; cases recorded
    cases lostIs : s.driver.lost (s.arrivalsEnv cfg) item a.markAt
    · obtain ⟨ungiven, undone⟩ := FlowDriverState.carried_unlost notice deadline isCarried recorded lostIs
      refine .inr (.inl ⟨?_, ungiven, undone⟩)
      rw [unfolded, ite_eq_right (by simp [recorded]), ite_eq_right (by simp [offers, lostIs])]
    · refine .inr (.inr ⟨by rw [unfolded, ite_eq_right (by simp [recorded]), ite_eq_left (by simp [lostIs])], ?_, notBoth⟩)
      have point : (item.notice.isSome || item.deadline.isSome) = false := by simp [notice, deadline]
      unfold FlowDriverState.lost at lostIs
      rw [point] at lostIs
      simp only [Bool.false_eq_true, ↓reduceIte, isCarried, recorded, Bool.not_false, Bool.and_true,
        Bool.or_eq_true] at lostIs
      exact lostIs
  · obtain ⟨given, marked⟩ := recordedIff.mp recorded
    obtain ⟨life, lifeIs, _, _, same⟩ := h.carried carried
    refine .inl ⟨?_, given, marked, life, lifeIs, same n below⟩
    rw [unfolded, ite_eq_left (by simp [offers, recorded])]

/-! ## On the states a run passes through -/

theorem EmittedReach.handleAll {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState), EmittedReach cfg s → s.LogsEnded →
      EmittedReach cfg (events.foldl (PipelineState.handle cfg env) s) := by
  intro events
  induction events with
  | nil => intro s h _; exact h
  | cons event rest ih => intro s h ended; exact ih _ (h.handle ended env event) (ended.handle cfg env event)

/-- What a run's handling of the events of a call of the queue passes through: from a state the run
reaches, with the queue the call returned, the state after any of the events, the oldest first. In
each, the keys whose life could not begin are unrun, the emitted rows logs are reached, and every
log's last line is ended. -/
theorem Reachable.handling {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (env : PipelineEnv) (q : QueueState) (events : List QueueEvent) :
    UnrunAll cfg began (events.foldl (handle cfg env) { s with queue := q })
      ∧ EmittedReach cfg (events.foldl (handle cfg env) { s with queue := q })
      ∧ (events.foldl (handle cfg env) { s with queue := q }).LogsEnded :=
  ⟨UnrunAll.handleAll env _ _ (h.unrunAll.same rfl rfl rfl) (h.logsEnded.same rfl rfl),
    EmittedReach.handleAll env _ _ (h.emittedReach.same rfl) (h.logsEnded.same rfl rfl),
    LogsEnded.handleAll cfg env _ _ (h.logsEnded.same rfl rfl)⟩

/-- `carried_earlier` of every state a run's handling passes through. -/
theorem Reachable.carried_earlier {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (env : PipelineEnv) (q : QueueState) (events : List QueueEvent) {key : Key}
    (unbegun : (events.foldl (handle cfg env) { s with queue := q }).unbegun cfg key = true)
    (rows : Emitted.told ((events.foldl (handle cfg env) { s with queue := q }).emittedOf cfg key) ≠ []) :
    (events.foldl (handle cfg env) { s with queue := q }).emittedOf cfg key = began.emittedOf cfg key
      ∧ ∃ life, Emitted.currentLife ((events.foldl (handle cfg env) { s with queue := q }).emittedOf cfg key) = some life
        ∧ Emitted.currentLife (began.emittedOf cfg key) = some life :=
  PipelineState.carried_earlier (h.handling env q events).1 (h.handling env q events).2.1 h.began_components.emitted unbegun rows

/-- `handle_carry_rows` of a start that every state a run's handling passes through handles. -/
theorem Reachable.handle_carry_rows {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (env : PipelineEnv) (q : QueueState) (events : List QueueEvent)
    {task : Task} {attempt running slots : Nat} {entry : Key × Nat × Nat}
    (named : LifeNamed cfg (events.foldl (handle cfg env) { s with queue := q }) task.key)
    (opened : Notices.closed ((events.foldl (handle cfg env) { s with queue := q }).noticesOf cfg task.key) = false)
    (carried : (handle cfg env (events.foldl (handle cfg env) { s with queue := q })
      (.start task attempt running slots)).carried = entry :: (events.foldl (handle cfg env) { s with queue := q }).carried) :
    (handle cfg env (events.foldl (handle cfg env) { s with queue := q }) (.start task attempt running slots)).carriedOf
        task.key = entry.2.2
      ∧ Emitted.told ((handle cfg env (events.foldl (handle cfg env) { s with queue := q })
          (.start task attempt running slots)).emittedOf cfg task.key)
        = (Emitted.rowsOf entry.2.1 ((events.foldl (handle cfg env) { s with queue := q }).emittedOf cfg task.key)).take
          (Emitted.carryCount (cfg.maxEmitted task.key)
            (Emitted.rowsOf entry.2.1 ((events.foldl (handle cfg env) { s with queue := q }).emittedOf cfg task.key)).length) :=
  let all := PipelineState.handle_carry_rows (h.handling env q events).2.2 (h.handling env q events).2.1 named opened carried
  ⟨all.2.2.2.2.2, all.2.2.2.1⟩

/-- `handle_starts_over` of a start that every state a run's handling passes through handles. -/
theorem Reachable.handle_starts_over {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (env : PipelineEnv) (q : QueueState) (events : List QueueEvent)
    {task : Task} {attempt running slots : Nat}
    (unbegun : (events.foldl (handle cfg env) { s with queue := q }).unbegun cfg task.key = true)
    (begins : env.beginFails task.key = false)
    (named : LifeNamed cfg (events.foldl (handle cfg env) { s with queue := q }) task.key)
    (opened : Notices.closed ((events.foldl (handle cfg env) { s with queue := q }).noticesOf cfg task.key) = false)
    (uncarried : carries task
      ((events.foldl (handle cfg env) { s with queue := q }).emittedOf cfg task.key) = false) :
    (handle cfg env (events.foldl (handle cfg env) { s with queue := q }) (.start task attempt running slots)).carried
        = (events.foldl (handle cfg env) { s with queue := q }).carried
      ∧ Emitted.told ((handle cfg env (events.foldl (handle cfg env) { s with queue := q })
          (.start task attempt running slots)).emittedOf cfg task.key) = [] :=
  let all := PipelineState.handle_starts_over (attempt := attempt) (running := running) (slots := slots)
    (h.handling env q events).2.2 (h.handling env q events).2.1 unbegun begins named opened uncarried
  ⟨all.1, all.2.2.2⟩

/-- The recorded merge never waits on a carried row that will not come. In every state a run
reaches, of an `Arrivals` that follows its record at a place where the record names a row the run
carried, neither available from the record nor lost to it: the row was not given and the task's
result was not; the task's life began in the invocation, and the row is one of its rows, which the
poll gives while the task runs or waits. -/
theorem Reachable.carried_waits {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) {item : ArrivalItem} {mark : Option ArrivalMark} {n source count : Nat}
    (notice : item.notice = none) (deadline : item.deadline = none)
    (row : item.row = some n) (carried : s.carried.lookup item.key = some (source, count)) (below : n < count)
    (unrecorded : s.driver.fromRecord (s.arrivalsEnv cfg) item mark = false)
    (unlost : s.driver.lost (s.arrivalsEnv cfg) item mark = false) :
    s.driver.givenItem item = false ∧ s.driver.isDone item.key = false
      ∧ (s.polled.lookup item.key).isSome = true ∧ n < lifeRows (s.emittedOf cfg item.key) := by
  obtain ⟨polled, _⟩ := h.carriedKept.1 item.key source count carried
  have carriedOfIs : s.carriedOf item.key = count := by
    unfold carriedOf
    cases p : s.polled.lookup item.key with
    | none => rw [p] at polled; cases polled
    | some _ => simp [carried]
  have isCarried : (s.arrivalsEnv cfg).carriedRow item = true := by
    simp [ArrivalsEnv.carriedRow, carriedBelow, arrivalsEnv, row, carriedOfIs, below]
  obtain ⟨ungiven, undone⟩ := FlowDriverState.carried_unlost notice deadline isCarried unrecorded unlost
  obtain ⟨_, _, _, within, _⟩ := h.carried carried
  exact ⟨ungiven, undone, polled, by omega⟩

end PipelineState

/-- info: 'Contraagent.PipelineState.handle_carries' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.handle_carries

/-- info: 'Contraagent.PipelineState.carried_earlier' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.carried_earlier

/-- info: 'Contraagent.PipelineState.handle_carry_rows' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.handle_carry_rows

/-- info: 'Contraagent.PipelineState.handle_starts_over' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.handle_starts_over

/-- info: 'Contraagent.PipelineState.Reachable.carried' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.carried

/-- info: 'Contraagent.PipelineState.Reachable.reads_carried' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.reads_carried

/-- info: 'Contraagent.PipelineState.Reachable.carried_waits' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.carried_waits

end Contraagent
