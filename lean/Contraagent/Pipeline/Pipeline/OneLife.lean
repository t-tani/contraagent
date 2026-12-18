import Contraagent.Pipeline.Pipeline.Unbegun
import Contraagent.Runs.Notices.Outcome
import Contraagent.Runs.Emitted.Carry

/-!
# One life: the emitted rows log follows the notices log

A task's life is numbered by its notices log (`Notices.life`): a `queued` event of the task begins
a new life when the current one ended (`Notices.reopen`), and nothing else appends a `reopened`
row. The emitted rows log begins the life the notices log holds as the task starts
(`beginLife`, a failed begin's `began` row included), so its current life is never after the
notices log's (`LifeNamed`, first part).

While a key's life has not begun in the invocation (`unbegun`) and its notices log is open, the
only rows of its emitted rows log that name the notices log's life are `began` rows, those of
begins that failed at a start of the key that the queue's log tells of (`LifeNamed`, second part):
a life the notices log opened after the last end has no row of an earlier invocation, for every
row of the emitted log names a life no later than the current one, which the end closed and the
`queued` event numbered past. A key with no notices log has no emitted row and no life begun in
the invocation (third part), for a task starts only after its `queued` event, which gives the key
its notices log. So a start of such a key that begins its life either opens it (`Emitted.begins`)
or finds it holding nothing but that `began` row, with the fingerprint of a task of the key that
started: no row, no question and no end of it, nothing to carry and nothing to tell
(`start_fresh`, `start_fingerprint`).
-/

namespace Contraagent

namespace PipelineState

/-- Each row of `rows` that names `life` is a `began` row that a start of a task of `key`, one the
queue's log `log` tells of, wrote with the task's fingerprint. -/
def BeganAtStarts (log : List QueueEvent) (key : Key) (life : Nat) (rows : List EmittedRow) : Prop :=
  ∀ row ∈ rows, row.life = life → ∃ task attempt running slots,
    QueueEvent.start task attempt running slots ∈ log ∧ task.key = key ∧ row = .began row.life task.fingerprint

theorem BeganAtStarts.mono {log log' : List QueueEvent} {key : Key} {life : Nat} {rows : List EmittedRow}
    (h : BeganAtStarts log key life rows) (sub : ∀ event ∈ log, event ∈ log') : BeganAtStarts log' key life rows :=
  fun row mem named =>
    let ⟨t, a, r, sl, told, its, is⟩ := h row mem named
    ⟨t, a, r, sl, sub _ told, its, is⟩

theorem BeganAtStarts.began {log : List QueueEvent} {key : Key} {life : Nat} {rows : List EmittedRow}
    (h : BeganAtStarts log key life rows) :
    ∀ row ∈ rows, row.life = life → ∃ fingerprint, row = .began row.life fingerprint :=
  fun row mem named =>
    let ⟨t, _, _, _, _, _, is⟩ := h row mem named
    ⟨t.fingerprint, is⟩

/-- What a key's two logs say of its lives in `s`: the current life of its emitted rows log is no
later than the life its notices log holds; while the key's life has not begun in the current
invocation and its notices log is open, every row of its emitted rows log that names the notices
log's life is a `began` row a start of the key wrote (`BeganAtStarts`); and a key with no notices
log has no emitted row and no life begun in the invocation. -/
def LifeNamed (cfg : PipelineConfig) (s : PipelineState) (key : Key) : Prop :=
  (Emitted.currentLife (s.emittedOf cfg key)).all (· ≤ Notices.life (s.noticesOf cfg key)) = true
    ∧ (s.unbegun cfg key = true → Notices.closed (s.noticesOf cfg key) = false →
      BeganAtStarts s.queue.log key (Notices.life (s.noticesOf cfg key)) (s.emittedOf cfg key))
    ∧ ((s.notices.lookup key).isNone = true → s.emittedOf cfg key = [] ∧ (s.polled.lookup key).isNone = true)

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
    have none := rowsOf_began_only _ _ (named.2.1 unbegun opened).began
    exact .inl ⟨rfl, current, none, by rw [Emitted.told_current _ _ current]; exact none⟩
  · exact .inr rfl

/-- The first `began` row of a life holds the fingerprint `fingerprintOf` gives. -/
theorem fingerprintOf_mem {life : Nat} {f : String} :
    ∀ {log : List EmittedRow}, Emitted.fingerprintOf life log = some f → EmittedRow.began life f ∈ log
  | [], is => by simp [Emitted.fingerprintOf] at is
  | .began l g :: rest, is => by
    by_cases same : l = life
    · subst same
      simp only [Emitted.fingerprintOf, ite_true, Option.some.injEq] at is
      subst is
      exact List.mem_cons_self
    · simp only [Emitted.fingerprintOf, same, ite_false] at is
      exact List.mem_cons_of_mem _ (fingerprintOf_mem is)
  | .emitted .. :: rest, is => List.mem_cons_of_mem _ (fingerprintOf_mem (by simpa [Emitted.fingerprintOf] using is))
  | .ended .. :: rest, is => List.mem_cons_of_mem _ (fingerprintOf_mem (by simpa [Emitted.fingerprintOf] using is))
  | .asked .. :: rest, is => List.mem_cons_of_mem _ (fingerprintOf_mem (by simpa [Emitted.fingerprintOf] using is))

/-- A start of a key whose life has not begun in the invocation, its notices log open, whose begin
does not open the life the notices log holds: that life is the current one, and it began with the
fingerprint of a task of the key whose start the queue's log tells of, by a begin that failed. -/
theorem start_fingerprint {cfg : PipelineConfig} {s : PipelineState} {key : Key} (named : LifeNamed cfg s key)
    (unbegun : s.unbegun cfg key = true) (opened : Notices.closed (s.noticesOf cfg key) = false)
    (stays : Emitted.begins (Notices.life (s.noticesOf cfg key)) (s.emittedOf cfg key) = false) :
    ∃ task attempt running slots, QueueEvent.start task attempt running slots ∈ s.queue.log ∧ task.key = key
      ∧ Emitted.currentLife (s.emittedOf cfg key) = some (Notices.life (s.noticesOf cfg key))
      ∧ Emitted.fingerprintOf (Notices.life (s.noticesOf cfg key)) (s.emittedOf cfg key) = some task.fingerprint := by
  have current := current_of_not_begins named.1 stays
  rcases Emitted.lifeAfter_some _ none _ current with none_ | ⟨f, mem⟩
  · cases none_
  obtain ⟨f', fp⟩ := Emitted.fingerprintOf_began mem
  obtain ⟨task, a, r, sl, told, its, is⟩ := named.2.1 unbegun opened _ (fingerprintOf_mem fp) rfl
  refine ⟨task, a, r, sl, told, its, current, ?_⟩
  simp only [EmittedRow.life, EmittedRow.began.injEq, true_and] at is
  rw [fp, is]

/-- A change of a key's notices log that appends rows and begins no life keeps the life it holds,
and a log it leaves open was open before it. -/
theorem calm_open {log more : List NoticeRow} (calm : Notices.life more = 0)
    (opened : Notices.closed (log ++ more) = false) : Notices.closed log = false ∧ Notices.life (log ++ more) = Notices.life log := by
  refine ⟨?_, by rw [Notices.life_append, calm, Nat.add_zero]⟩
  cases ended : Notices.closed log
  · rfl
  · rw [Notices.closed_stays ended calm] at opened; cases opened


/-- An answer, a person's notice or a sent notice appends rows that begin no life. -/
theorem send_lifeless (sender : NoticeSender) (text : String) (maxNotices maxLength : Option Nat) (log : List NoticeRow) :
    ∃ more, (Notices.send sender text maxNotices maxLength log).1 = log ++ more ∧ Notices.life more = 0 := by
  unfold Notices.send
  split
  · exact ⟨[.sent sender text none none], rfl, by simp [Notices.life]⟩
  · unfold Notices.refuse
    cases sender
    · exact ⟨[], by simp, rfl⟩
    · exact ⟨[.refused _ _ _ _ _], rfl, by simp [Notices.life]⟩

theorem sendAnswer_lifeless (life question : Nat) (text : String) (ended : Bool) (log : List NoticeRow) :
    ∃ more, (Notices.sendAnswer life question text ended log).1 = log ++ more ∧ Notices.life more = 0 := by
  unfold Notices.sendAnswer
  split
  · exact ⟨[], by simp, rfl⟩
  · split
    · exact ⟨[_], rfl, by simp [Notices.life]⟩
    · exact ⟨[_], rfl, by simp [Notices.life]⟩

/-- The notices the run places keep the life of the log and whether it ended. -/
theorem placeAll_same (life : Option Nat) (key : Key) (maxNotices maxLength : Option Nat) (notes : List FlowNotice)
    (log : List NoticeRow) (side : life = some (Notices.life log) ∨ Notices.closed log = true) :
    Notices.life (placeAll life key maxNotices maxLength log notes).1 = Notices.life log
      ∧ Notices.closed (placeAll life key maxNotices maxLength log notes).1 = Notices.closed log :=
  (placeAll_placed life key maxNotices maxLength notes log side).keeps
    (fun next => Notices.life next = Notices.life log ∧ Notices.closed next = Notices.closed log)
    (fun _ _ _ _ _ _ _ held => ⟨by rw [Notices.notify_life, held.1], by rw [Notices.notify_closed, held.2]⟩) ⟨rfl, rfl⟩

theorem handle_log (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (event : QueueEvent) :
    (handle cfg env s event).queue.log = s.queue.log :=
  (handle_parts cfg env s event).1.log

/-- `LifeNamed` of every key, and a notices log of every key the queue's log tells of as queued. -/
def LivesNamed (cfg : PipelineConfig) (s : PipelineState) : Prop :=
  (∀ key, LifeNamed cfg s key) ∧ QueuedLogged s

theorem withNotices_lookup_none {cfg : PipelineConfig} (s : PipelineState) (changed key : Key)
    (change : List NoticeRow → List NoticeRow)
    (none_ : ((s.withNotices cfg changed change).notices.lookup key).isNone = true) :
    key ≠ changed ∧ (s.notices.lookup key).isNone = true := by
  have had : ∀ h : (s.notices.lookup key).isSome = true ∨ key = changed, False := fun had => by
    have := withNotices_logged (cfg := cfg) s changed key change had
    rw [Option.isNone_iff_eq_none] at none_
    rw [none_] at this
    cases this
  refine ⟨fun same => had (.inr same), ?_⟩
  cases look : s.notices.lookup key with
  | none => rfl
  | some _ => exact (had (.inl (by rw [look]; rfl))).elim

/-- A state with the same emitted rows, the same notices, the same queue's log and the same keys
whose life began. -/
theorem LivesNamed.same {cfg : PipelineConfig} {s t : PipelineState} (h : LivesNamed cfg s)
    (polled : ∀ key, (t.polled.lookup key).isNone = (s.polled.lookup key).isNone) (emitted : t.emitted = s.emitted)
    (notices : t.notices = s.notices) (log : t.queue.log = s.queue.log) : LivesNamed cfg t := by
  refine ⟨fun key => ?_, fun task mem => ?_⟩
  · have e : t.emittedOf cfg key = s.emittedOf cfg key := by simp only [emittedOf, emittedLog, emitted]
    have n : t.noticesOf cfg key = s.noticesOf cfg key := by simp only [noticesOf, noticesLog, notices]
    have u : t.unbegun cfg key = s.unbegun cfg key := by simp only [unbegun, polled]
    unfold LifeNamed
    rw [e, n, u, notices, log, polled]
    exact h.1 key
  · rw [notices]; exact h.2 task (by rw [← log]; exact mem)

/-- A change of one key's notices log that appends rows: a log it leaves open, of a key whose life
could not begin, holds a new life, after every life its emitted rows name, or the same life and was
open before it. -/
theorem LivesNamed.withNotices {cfg : PipelineConfig} {s : PipelineState} (h : LivesNamed cfg s)
    (ended : s.LogsEnded) (changed : Key) (change : List NoticeRow → List NoticeRow) (grows : ∀ log, log <+: change log)
    (calm : s.unbegun cfg changed = true → Notices.closed (change (s.noticesOf cfg changed)) = false →
      (Notices.life (change (s.noticesOf cfg changed)) = Notices.life (s.noticesOf cfg changed) + 1
          ∧ ∀ row ∈ s.emittedOf cfg changed, row.life ≤ Notices.life (s.noticesOf cfg changed))
        ∨ (Notices.life (change (s.noticesOf cfg changed)) = Notices.life (s.noticesOf cfg changed)
          ∧ Notices.closed (s.noticesOf cfg changed) = false)) :
    LivesNamed cfg (s.withNotices cfg changed change) := by
  refine ⟨fun key => ?_, h.2.withNotices changed change⟩
  have e : (s.withNotices cfg changed change).emittedOf cfg key = s.emittedOf cfg key := rfl
  have u : (s.withNotices cfg changed change).unbegun cfg key = s.unbegun cfg key := rfl
  have entry : ((s.withNotices cfg changed change).notices.lookup key).isNone = true →
      (s.notices.lookup key).isNone = true := fun none_ => (withNotices_lookup_none s changed key change none_).2
  obtain ⟨below, fresh, logged⟩ := h.1 key
  refine ⟨?_, ?_, fun none_ => logged (entry none_)⟩
  all_goals rw [e, noticesOf_change ended cfg changed key change grows]
  all_goals (try rw [u])
  · split
    · rename_i same
      subst same
      obtain ⟨more, is⟩ := grows (s.noticesOf cfg key)
      rw [← is]
      cases current : Emitted.currentLife (s.emittedOf cfg key) with
      | none => rfl
      | some now =>
        rw [current] at below
        simp only [Option.all_some, decide_eq_true_eq, Notices.life_append] at below ⊢
        omega
    · exact below
  · split
    · rename_i same
      subst same
      intro unbegun opened row mem named
      rcases calm unbegun opened with ⟨plus, past⟩ | ⟨stays, wasOpen⟩
      · have := past row mem
        omega
      · exact fresh unbegun wasOpen row mem (by rw [named, stays])
    · exact fresh

/-- A change of one key's emitted rows log that appends rows and keeps its current life no later
than the notices log's; of a key whose life could not begin and whose notices log is open, appends
only `began` rows a start of the key wrote; and of a key with no notices log, changes nothing. -/
theorem LivesNamed.withEmitted {cfg : PipelineConfig} {s : PipelineState} (h : LivesNamed cfg s)
    (ended : s.LogsEnded) (changed : Key) (change : List EmittedRow → List EmittedRow) (grows : ∀ log, log <+: change log)
    (below : (Emitted.currentLife (s.emittedOf cfg changed)).all (· ≤ Notices.life (s.noticesOf cfg changed)) = true →
      (Emitted.currentLife (change (s.emittedOf cfg changed))).all (· ≤ Notices.life (s.noticesOf cfg changed)) = true)
    (opened : s.unbegun cfg changed = true → Notices.closed (s.noticesOf cfg changed) = false →
      ∃ more, change (s.emittedOf cfg changed) = s.emittedOf cfg changed ++ more
        ∧ BeganAtStarts s.queue.log changed (Notices.life (s.noticesOf cfg changed)) more)
    (entry : (s.notices.lookup changed).isNone = true → change (s.emittedOf cfg changed) = s.emittedOf cfg changed) :
    LivesNamed cfg (s.withEmitted cfg changed change) := by
  refine ⟨fun key => ?_, fun task mem => h.2 task mem⟩
  have n : (s.withEmitted cfg changed change).noticesOf cfg key = s.noticesOf cfg key := rfl
  have u : (s.withEmitted cfg changed change).unbegun cfg key = s.unbegun cfg key := rfl
  have p : (s.withEmitted cfg changed change).polled = s.polled := rfl
  have l : (s.withEmitted cfg changed change).notices = s.notices := rfl
  have q : (s.withEmitted cfg changed change).queue = s.queue := rfl
  unfold LifeNamed
  rw [n, u, p, l, q, emittedOf_change ended cfg changed key change grows]
  split
  · rename_i same
    subst same
    obtain ⟨now, fresh, logged⟩ := h.1 key
    refine ⟨below now, fun unbegun open_ row mem named => ?_, fun none_ => by rw [entry none_]; exact logged none_⟩
    obtain ⟨more, is, began⟩ := opened unbegun open_
    rw [is] at mem
    rcases List.mem_append.mp mem with old | new
    · exact fresh unbegun open_ row old named
    · exact began row new named
  · exact h.1 key

/-- The begin of a key's life at its start, a key with a notices log, and its entry in `polled`:
the key's life began. -/
theorem LivesNamed.begin {cfg : PipelineConfig} {s : PipelineState} (h : LivesNamed cfg s)
    (ended : s.LogsEnded) (key : Key) (change : List EmittedRow → List EmittedRow) (grows : ∀ log, log <+: change log)
    (below : (Emitted.currentLife (s.emittedOf cfg key)).all (· ≤ Notices.life (s.noticesOf cfg key)) = true →
      (Emitted.currentLife (change (s.emittedOf cfg key))).all (· ≤ Notices.life (s.noticesOf cfg key)) = true)
    (entry : (s.notices.lookup key).isSome = true) :
    LivesNamed cfg ((s.withEmitted cfg key change).withPolled key 0) := by
  refine ⟨fun other => ?_, fun task mem => h.2 task mem⟩
  have n : ((s.withEmitted cfg key change).withPolled key 0).noticesOf cfg other = s.noticesOf cfg other := rfl
  have e : ((s.withEmitted cfg key change).withPolled key 0).emittedOf cfg other
      = (s.withEmitted cfg key change).emittedOf cfg other := rfl
  have l : ((s.withEmitted cfg key change).withPolled key 0).notices = s.notices := rfl
  have q : ((s.withEmitted cfg key change).withPolled key 0).queue = s.queue := rfl
  unfold LifeNamed
  rw [n, e, l, q, emittedOf_change ended cfg key other change grows]
  by_cases same : other = key
  · subst same
    refine ⟨by rw [ite_eq_left rfl]; exact below (h.1 other).1, fun un => ?_, fun none_ => ?_⟩
    · simp [unbegun, withPolled] at un
    · rw [Option.isNone_iff_eq_none] at none_
      rw [none_] at entry
      cases entry
  · have look : ((s.withEmitted cfg key change).withPolled key 0).polled.lookup other = s.polled.lookup other := by
      show ((key, 0) :: (s.withEmitted cfg key change).polled.filter (·.1 != key)).lookup other = _
      rw [lookup_set, ite_eq_right same]
      rfl
    have kept : ((s.withEmitted cfg key change).withPolled key 0).unbegun cfg other = s.unbegun cfg other := by
      simp only [unbegun, look]
    rw [kept, look, ite_eq_right same]
    exact h.1 other

/-- The end of a key's life in the invocation: an `ended` row, of a key whose life began. -/
theorem LivesNamed.finishLife {cfg : PipelineConfig} {s : PipelineState} (h : LivesNamed cfg s)
    (ended : s.LogsEnded) (key : Key) : LivesNamed cfg (s.finishLife cfg key) := by
  unfold PipelineState.finishLife
  refine h.withEmitted ended key _ (finishLife_grows s key) (fun now => ?_) (fun un _ => ⟨[], ?_, fun _ mem => nomatch mem⟩)
    (fun none_ => ?_)
  · split
    · rcases Emitted.finish_log (s.emittedOf cfg key) with same | ⟨_, _, _, is⟩
      · rw [same]; exact now
      · rw [is]; simpa using now
    · exact now
  · simp only [unbegun, Bool.and_eq_true, Option.isNone_iff_eq_none] at un
    simp [un.2]
  · have := ((h.1 key).2.2 none_).2
    simp only [Option.isNone_iff_eq_none] at this
    simp [this]

/-- The run places the notices it holds for a key: rows that keep its life and whether it ended. -/
theorem LivesNamed.place {cfg : PipelineConfig} {s : PipelineState} (h : LivesNamed cfg s)
    (ended : s.LogsEnded) (key : Key) {fails : Bool} : LivesNamed cfg (s.place cfg key fails) := by
  rcases place_cases cfg s key fails with ⟨_, is⟩ | ⟨_, is⟩ <;> rw [is]
  · exact h.same (fun _ => rfl) rfl rfl rfl
  · have same := placeAll_same (s.noticeLife cfg key) key (cfg.maxNotices key) (cfg.maxLength key) s.notes
      (s.noticesOf cfg key) (noticeLife_side s cfg key)
    exact (h.withNotices ended key _ (placeAll_grows _ _ _ _ _) fun _ opened =>
      .inr ⟨same.1, by rw [← same.2]; exact opened⟩).same (fun _ => rfl) rfl rfl rfl

/-- A notice of flow code: held, or rows that keep the log's life and whether it ended. -/
theorem LivesNamed.notify {cfg : PipelineConfig} {s : PipelineState} (h : LivesNamed cfg s)
    (ended : s.LogsEnded) (key : Key) (id : NoticeId) (text : String) :
    LivesNamed cfg (s.notify cfg key id text) := by
  rcases notify_cases cfg s key id text with is | is <;> rw [is]
  · exact h.same (fun _ => rfl) rfl rfl rfl
  · exact (h.withNotices ended key _ (Notices.notify_grows _ _ _ _ _) fun _ opened =>
      .inr ⟨Notices.notify_life _ _ _ _ _ _, by rw [← Notices.notify_closed _ _ _ _ _ (s.noticesOf cfg key)]; exact opened⟩).same
      (fun _ => rfl) rfl rfl rfl

/-- A change of a key's notices log that appends rows beginning no life. -/
theorem LivesNamed.withCalm {cfg : PipelineConfig} {s : PipelineState} (h : LivesNamed cfg s)
    (ended : s.LogsEnded) (key : Key) (change : List NoticeRow → List NoticeRow) (grows : ∀ log, log <+: change log)
    (calm : ∃ more, change (s.noticesOf cfg key) = s.noticesOf cfg key ++ more ∧ Notices.life more = 0) :
    LivesNamed cfg (s.withNotices cfg key change) := by
  obtain ⟨more, is, zero⟩ := calm
  refine h.withNotices ended key change grows fun _ opened => ?_
  rw [is] at opened ⊢
  obtain ⟨wasOpen, life⟩ := calm_open zero opened
  exact .inr ⟨life, wasOpen⟩

/-- What a `start` event the run handles finds of its task's key, when the key's life has not begun
in the invocation: a notices log, open. -/
def StartReady (cfg : PipelineConfig) (s : PipelineState) (event : QueueEvent) : Prop :=
  ∀ task attempt running slots, event = .start task attempt running slots → s.unbegun cfg task.key = true →
    (s.notices.lookup task.key).isSome = true ∧ Notices.closed (s.noticesOf cfg task.key) = false

/-- The run handles an event of the queue's log; of a `start`, one that finds its key ready. -/
theorem LivesNamed.handle {cfg : PipelineConfig} {s : PipelineState} (h : LivesNamed cfg s)
    (ended : s.LogsEnded) (reach : ∀ key, Emitted.Reachable (fun _ => cfg.maxEmitted key) (s.emittedOf cfg key))
    (env : PipelineEnv) (event : QueueEvent) (told : event ∈ s.queue.log) (ready : StartReady cfg s event) :
    LivesNamed cfg (PipelineState.handle cfg env s event) := by
  cases event with
  | queued task =>
    refine h.withNotices ended _ _ Notices.reopen_grows fun _ _ => ?_
    unfold Notices.reopen
    split
    · refine .inl ⟨by simp [Notices.life_append, Notices.life], fun row mem => ?_⟩
      obtain ⟨now, current, past⟩ := (reach task.key).below row mem
      have below := (h.1 task.key).1
      rw [current] at below
      simp only [Option.all_some, decide_eq_true_eq] at below
      omega
    · rename_i was
      exact .inr ⟨rfl, by simpa using was⟩
  | start task attempt running slots =>
    simp only [PipelineState.handle]
    split
    · rename_i fails
      have un : s.unbegun cfg task.key = true := by
        simp only [Bool.and_eq_true] at fails; exact fails.1
      obtain ⟨entry, _⟩ := ready task attempt running slots rfl un
      split
      · refine (h.withEmitted ended task.key _ (Emitted.begin_prefix task.fingerprint _) (fun now => ?_)
          (fun _ _ => ?_) (fun none_ => ?_)).place (ended.withEmitted cfg _ _) task.key
        · rcases Emitted.begin_log task.fingerprint (Notices.life (s.noticesOf cfg task.key)) (s.emittedOf cfg task.key)
            with same | ⟨_, is⟩
          · rw [same]; exact now
          · rw [is]; simp
        · rcases Emitted.begin_log task.fingerprint (Notices.life (s.noticesOf cfg task.key)) (s.emittedOf cfg task.key)
            with same | ⟨_, is⟩
          · exact ⟨[], by rw [same, List.append_nil], fun _ mem => nomatch mem⟩
          · refine ⟨[.began _ task.fingerprint], is, fun row mem _ => ?_⟩
            rw [List.mem_singleton.mp mem]
            exact ⟨task, attempt, running, slots, told, rfl, rfl⟩
        · rw [Option.isNone_iff_eq_none] at none_
          rw [none_] at entry
          cases entry
      · exact h.place ended task.key
    · refine LivesNamed.place ?_ ?_ task.key
      · split
        · rename_i un
          obtain ⟨entry, _⟩ := ready task attempt running slots rfl un
          refine (h.begin ended task.key _ (beginRows_prefix _ task _) (fun now => ?_) entry).same
            (fun _ => rfl) rfl rfl rfl
          cases opens : Emitted.begins (Notices.life (s.noticesOf cfg task.key)) (s.emittedOf cfg task.key)
          · rw [beginRows_stays _ _ _ _ opens]; exact now
          · rw [(beginRows_shape (reach task.key) (cfg.maxEmitted task.key) task opens).1]; simp
        · exact h.same (fun _ => rfl) rfl rfl rfl
      · split
        · exact ((ended.withEmitted cfg _ _).same rfl rfl).same rfl rfl
        · exact ended.same rfl rfl
  | ended result attempt =>
    have closing : LivesNamed cfg ((s.finishLife cfg result.task.key).withNotices cfg result.task.key Notices.close) :=
      (h.finishLife ended _).withNotices (ended.finishLife cfg _) _ _ Notices.close_grows fun _ opened => by
        rw [Notices.closed_close] at opened; cases opened
    exact (closing.same (t := ((s.finishLife cfg result.task.key).withNotices cfg result.task.key
        Notices.close).unmarkEnded result.task.key) (fun _ => rfl) rfl rfl rfl).place
      (((ended.finishLife cfg _).withNotices cfg _ _).same rfl rfl) _
  | deferred task cause =>
    have closing : LivesNamed cfg ((s.finishLife cfg task.key).withNotices cfg task.key Notices.close) :=
      (h.finishLife ended _).withNotices (ended.finishLife cfg _) _ _ Notices.close_grows fun _ opened => by
        rw [Notices.closed_close] at opened; cases opened
    exact (closing.same (t := ((s.finishLife cfg task.key).withNotices cfg task.key
        Notices.close).unmarkDeferred task.key) (fun _ => rfl) rfl rfl rfl).place
      (((ended.finishLife cfg _).withNotices cfg _ _).same rfl rfl) _
  | result => exact h.same (fun _ => rfl) rfl rfl rfl
  | finished => exact h.same (fun _ => rfl) rfl rfl rfl
  | asked task number =>
    rw [handle_asked]
    exact h.same (fun _ => rfl) rfl rfl (by rw [← handle_asked]; exact handle_log cfg env s _)
  | continued => exact h
  | duplicateKeyRefused => exact h
  | retry => exact h
  | throttle => exact h

end PipelineState

end Contraagent
