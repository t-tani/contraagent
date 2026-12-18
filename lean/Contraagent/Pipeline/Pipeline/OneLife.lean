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

end PipelineState

end Contraagent
