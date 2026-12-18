import Contraagent.Pipeline.Pipeline.Unbegun
import Contraagent.Runs.Notices.Outcome
import Contraagent.Runs.Emitted.Carry

/-!
# One life: the emitted rows log follows the notices log

A task's life is numbered by its notices log (`Notices.life`): a `queued` event of the task begins
a new life when the current one ended (`Notices.reopen`), and nothing else appends a `reopened`
row. The emitted rows log begins the life the notices log holds as the task starts
(`beginLife`, a failed begin's `began` row included), so its current life is never after the
notices log's (`LifeNamed`, first half).

While a key's life has not begun in the invocation (`unbegun`) and its notices log is open, the
only rows of its emitted rows log that name the notices log's life are `began` rows, those of
begins that failed at a start of the key in the invocation (`LifeNamed`, second half): a life
the notices log opened after the last end has no row of an earlier invocation, for every row of
the emitted log names a life no later than the current one, which the end closed and the
`queued` event numbered past. So a start of such a key that begins its life either opens it
(`Emitted.begins`) or finds it holding nothing but that `began` row: no row, no question and no
end of it, nothing to carry and nothing to tell (`start_fresh`).
-/

namespace Contraagent

namespace PipelineState

/-- What a key's two logs say of its lives in `s`: the current life of its emitted rows log is no
later than the life its notices log holds; and while the key's life has not begun in the current
invocation and its notices log is open, every row of its emitted rows log that names the notices
log's life is a `began` row. -/
def LifeNamed (cfg : PipelineConfig) (s : PipelineState) (key : Key) : Prop :=
  (Emitted.currentLife (s.emittedOf cfg key)).all (· ≤ Notices.life (s.noticesOf cfg key)) = true
    ∧ (s.unbegun cfg key = true → Notices.closed (s.noticesOf cfg key) = false →
      ∀ row ∈ s.emittedOf cfg key, row.life = Notices.life (s.noticesOf cfg key) →
        ∃ fingerprint, row = .began row.life fingerprint)

/-- A log whose rows that name `life` are all `began` rows holds no row of that life. -/
theorem rowsOf_began_only (life : Nat) :
    ∀ log : List EmittedRow, (∀ row ∈ log, row.life = life → ∃ fingerprint, row = .began row.life fingerprint) →
      Emitted.rowsOf life log = [] := by
  intro log
  induction log with
  | nil => intro _; rfl
  | cons row rest ih =>
    intro only
    have restOnly : ∀ r ∈ rest, r.life = life → ∃ fingerprint, r = .began r.life fingerprint :=
      fun r mem => only r (List.mem_cons_of_mem _ mem)
    cases row with
    | emitted l seq attempt session carriedFrom =>
      by_cases same : l = life
      · obtain ⟨_, is⟩ := only _ List.mem_cons_self (by simp [EmittedRow.life, same])
        cases is
      · simp [Emitted.rowsOf, same, ih restOnly]
    | began l fingerprint => simp [Emitted.rowsOf, ih restOnly]
    | ended l count => simp [Emitted.rowsOf, ih restOnly]
    | asked l number attempt session => simp [Emitted.rowsOf, ih restOnly]

/-- A begin of the life `life` that does not open it, in a log whose current life is no later than
`life`: the current life is `life`. -/
theorem current_of_not_begins {life : Nat} {log : List EmittedRow}
    (below : (Emitted.currentLife log).all (· ≤ life) = true) (stays : Emitted.begins life log = false) :
    Emitted.currentLife log = some life := by
  unfold Emitted.begins at stays
  cases current : Emitted.currentLife log with
  | none => rw [current] at stays; cases stays
  | some now =>
    rw [current] at stays below
    simp only [Option.all_some, decide_eq_true_eq, decide_eq_false_iff_not, Nat.not_lt] at stays below
    rw [Nat.le_antisymm below stays]

/-- What a start of a key whose life has not begun in the invocation finds, its notices log open:
the life the notices log holds is the current one of the emitted rows log, which holds no row of it,
so a session of the task is told none; or the begin opens it. -/
theorem start_fresh {cfg : PipelineConfig} {s : PipelineState} {key : Key} (named : LifeNamed cfg s key)
    (unbegun : s.unbegun cfg key = true) (opened : Notices.closed (s.noticesOf cfg key) = false) :
    (Emitted.begins (Notices.life (s.noticesOf cfg key)) (s.emittedOf cfg key) = false
        ∧ Emitted.currentLife (s.emittedOf cfg key) = some (Notices.life (s.noticesOf cfg key))
        ∧ Emitted.rowsOf (Notices.life (s.noticesOf cfg key)) (s.emittedOf cfg key) = []
        ∧ Emitted.told (s.emittedOf cfg key) = [])
      ∨ Emitted.begins (Notices.life (s.noticesOf cfg key)) (s.emittedOf cfg key) = true := by
  cases opens : Emitted.begins (Notices.life (s.noticesOf cfg key)) (s.emittedOf cfg key)
  · have current := current_of_not_begins named.1 opens
    have none := rowsOf_began_only _ _ (named.2 unbegun opened)
    exact .inl ⟨rfl, current, none, by rw [Emitted.told_current _ _ current]; exact none⟩
  · exact .inr rfl

/-- A change of a key's notices log that appends rows and begins no life keeps the life it holds,
and a log it leaves open was open before it. -/
theorem calm_open {log more : List NoticeRow} (calm : Notices.life more = 0)
    (opened : Notices.closed (log ++ more) = false) : Notices.closed log = false ∧ Notices.life (log ++ more) = Notices.life log := by
  refine ⟨?_, by rw [Notices.life_append, calm, Nat.add_zero]⟩
  cases ended : Notices.closed log
  · rfl
  · rw [Notices.closed_stays ended calm] at opened; cases opened


/-- `LifeNamed` of every key. -/
def LivesNamed (cfg : PipelineConfig) (s : PipelineState) : Prop :=
  ∀ key, LifeNamed cfg s key

/-- A state with the same emitted rows, the same notices and the same keys whose life could not
begin. -/
theorem LivesNamed.same {cfg : PipelineConfig} {s t : PipelineState} (h : LivesNamed cfg s)
    (unbegun : t.unbegun cfg = s.unbegun cfg) (emitted : t.emitted = s.emitted) (notices : t.notices = s.notices) :
    LivesNamed cfg t := by
  intro key
  have e : t.emittedOf cfg key = s.emittedOf cfg key := by simp only [emittedOf, emittedLog, emitted]
  have n : t.noticesOf cfg key = s.noticesOf cfg key := by simp only [noticesOf, noticesLog, notices]
  unfold LifeNamed
  rw [e, n, unbegun]
  exact h key

/-- A change of one key's notices log that appends rows: a log it leaves open, of a key whose life
could not begin, holds a new life, or the same life and was open before it. -/
theorem LivesNamed.withNotices {cfg : PipelineConfig} {s : PipelineState} (h : LivesNamed cfg s)
    (ended : s.LogsEnded) (reach : ∀ key, Emitted.Reachable (fun _ => cfg.maxEmitted key) (s.emittedOf cfg key))
    (changed : Key) (change : List NoticeRow → List NoticeRow) (grows : ∀ log, log <+: change log)
    (calm : s.unbegun cfg changed = true → Notices.closed (change (s.noticesOf cfg changed)) = false →
      Notices.life (change (s.noticesOf cfg changed)) = Notices.life (s.noticesOf cfg changed) + 1
        ∨ (Notices.life (change (s.noticesOf cfg changed)) = Notices.life (s.noticesOf cfg changed)
          ∧ Notices.closed (s.noticesOf cfg changed) = false)) :
    LivesNamed cfg (s.withNotices cfg changed change) := by
  intro key
  have e : (s.withNotices cfg changed change).emittedOf cfg key = s.emittedOf cfg key := rfl
  have u : (s.withNotices cfg changed change).unbegun cfg key = s.unbegun cfg key := rfl
  unfold LifeNamed
  rw [e, u, noticesOf_change ended cfg changed key change grows]
  split
  · rename_i same
    subst same
    obtain ⟨below, fresh⟩ := h key
    obtain ⟨more, is⟩ := grows (s.noticesOf cfg key)
    refine ⟨?_, fun unbegun opened row mem named => ?_⟩
    · rw [← is]
      cases current : Emitted.currentLife (s.emittedOf cfg key) with
      | none => rfl
      | some now =>
        rw [current] at below
        simp only [Option.all_some, decide_eq_true_eq, Notices.life_append] at below ⊢
        omega
    · rcases calm unbegun opened with plus | ⟨stays, wasOpen⟩
      · obtain ⟨now, current, past⟩ := (reach key).below row mem
        rw [current] at below
        simp only [Option.all_some, decide_eq_true_eq] at below
        omega
      · exact fresh unbegun wasOpen row mem (by rw [named, stays])
  · exact h key

/-- A change of one key's emitted rows log that appends rows and keeps its current life no later
than the notices log's, and, of a key whose life could not begin and whose notices log is open,
appends only `began` rows. -/
theorem LivesNamed.withEmitted {cfg : PipelineConfig} {s : PipelineState} (h : LivesNamed cfg s)
    (ended : s.LogsEnded) (changed : Key) (change : List EmittedRow → List EmittedRow) (grows : ∀ log, log <+: change log)
    (below : (Emitted.currentLife (s.emittedOf cfg changed)).all (· ≤ Notices.life (s.noticesOf cfg changed)) = true →
      (Emitted.currentLife (change (s.emittedOf cfg changed))).all (· ≤ Notices.life (s.noticesOf cfg changed)) = true)
    (opened : s.unbegun cfg changed = true → Notices.closed (s.noticesOf cfg changed) = false →
      ∃ more, change (s.emittedOf cfg changed) = s.emittedOf cfg changed ++ more
        ∧ ∀ row ∈ more, ∃ fingerprint, row = .began row.life fingerprint) :
    LivesNamed cfg (s.withEmitted cfg changed change) := by
  intro key
  have n : (s.withEmitted cfg changed change).noticesOf cfg key = s.noticesOf cfg key := rfl
  have u : (s.withEmitted cfg changed change).unbegun cfg key = s.unbegun cfg key := rfl
  unfold LifeNamed
  rw [n, u, emittedOf_change ended cfg changed key change grows]
  split
  · rename_i same
    subst same
    obtain ⟨now, fresh⟩ := h key
    refine ⟨below now, fun unbegun open_ row mem named => ?_⟩
    obtain ⟨more, is, began⟩ := opened unbegun open_
    rw [is] at mem
    rcases List.mem_append.mp mem with old | new
    · exact fresh unbegun open_ row old named
    · exact began row new
  · exact h key

/-- The begin of a key's life at its start, and its entry in `polled`: the key's life began. -/
theorem LivesNamed.begin {cfg : PipelineConfig} {s : PipelineState} (h : LivesNamed cfg s)
    (ended : s.LogsEnded) (key : Key) (change : List EmittedRow → List EmittedRow) (grows : ∀ log, log <+: change log)
    (below : (Emitted.currentLife (s.emittedOf cfg key)).all (· ≤ Notices.life (s.noticesOf cfg key)) = true →
      (Emitted.currentLife (change (s.emittedOf cfg key))).all (· ≤ Notices.life (s.noticesOf cfg key)) = true) :
    LivesNamed cfg ((s.withEmitted cfg key change).withPolled key 0) := by
  intro other
  have n : ((s.withEmitted cfg key change).withPolled key 0).noticesOf cfg other = s.noticesOf cfg other := rfl
  have e : ((s.withEmitted cfg key change).withPolled key 0).emittedOf cfg other
      = (s.withEmitted cfg key change).emittedOf cfg other := rfl
  unfold LifeNamed
  rw [n, e, emittedOf_change ended cfg key other change grows]
  by_cases same : other = key
  · subst same
    refine ⟨by rw [ite_eq_left rfl]; exact below (h other).1, fun un => ?_⟩
    simp [unbegun, withPolled] at un
  · have look : ((s.withEmitted cfg key change).withPolled key 0).polled.lookup other = s.polled.lookup other := by
      show ((key, 0) :: (s.withEmitted cfg key change).polled.filter (·.1 != key)).lookup other = _
      rw [lookup_set, ite_eq_right same]
      rfl
    have kept : ((s.withEmitted cfg key change).withPolled key 0).unbegun cfg other = s.unbegun cfg other := by
      simp only [unbegun, look]
    rw [kept, ite_eq_right same]
    exact h other

end PipelineState

end Contraagent
