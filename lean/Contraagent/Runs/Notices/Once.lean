import Contraagent.Runs.Notices

/-!
# Each session is handed each notice once, in order

Of the description of a task's notices, in every log they reach (`Reachable`): from no log,
by any sends, takes, closes, reopens, answers, handings of an answer and notices of flow code with
an id, in any order, from any senders and sessions and under any caps, so also by hooks that run at
once and senders that race them. Each takes its
turn under the key's lock. Every prefix of a log they reach is a log they reach
(`Reachable.prefix`), so what is proved here of the current life holds of each earlier life
as it ended.

The numbers handed to a session increase (`Reachable.handed_increasing`), so none is handed
to it twice (`Reachable.handed_nodup`). Each was handed in a life it is eligible in
(`Reachable.handed_eligible`), so a notice of flow code is handed only in the life it was
sent in (`Reachable.no_stale_flow`). Of the notices eligible in the current life, a session
was handed the first ones, in the order sent, none passed over
(`Reachable.handed_prefix_life`). A session first handed notices in the current life, as a
fresh hop or attempt is, was handed only such notices (`Reachable.handed_prefix_fresh`), and
in the first life these are the first notices sent (`Reachable.handed_prefix`). A session
that takes holds every notice eligible in the current life (`take_all`), so a fresh hop or
attempt is handed, as its first round begins, the notices of its life that the sessions
before it were handed (`start_holds`). Once the current life ended, no notice is sent or
handed (`send_closed`, `take_closed`) and the iteration of a Python task ends (`ask_ends`),
so a cancel, which closes the log, lets its function return (`ask_close`); a new life
accepts notices again (`reopen_opens`, `send_reopen`). Notices keep the agent working, when
it would stop, at most once for each notice sent (`Reachable.final_bounded`). In the first
life, `closed` is whether the log holds a `closed` row, and a session's pending notices are
all those sent that it was not handed yet, of either sender (`closed_first_life`,
`pending_first_life`).
-/

namespace Contraagent.Notices

/-- The logs a task's notices reach: from no log, by any sends, takes, closes and reopens, any
answers and handings of answers, and any notices of flow code with an id whose id takes effect in
the current life or in a life that ended, in any order, from any senders and sessions and under any
caps. -/
inductive Reachable : List NoticeRow → Prop
  | empty : Reachable []
  | send (log : List NoticeRow) (sender : NoticeSender) (text : String) (maxNotices maxLength : Option Nat) :
      Reachable log → Reachable (send sender text maxNotices maxLength log).1
  | take (log : List NoticeRow) (session : String) (point : NoticePoint) :
      Reachable log → Reachable (take session point log).1
  | close (log : List NoticeRow) : Reachable log → Reachable (close log)
  | reopen (log : List NoticeRow) : Reachable log → Reachable (reopen log)
  | sendAnswer (log : List NoticeRow) (life question : Nat) (text : String) (ended : Bool) :
      Reachable log → Reachable (sendAnswer life question text ended log).1
  | handAnswer (log : List NoticeRow) (session : String) (life question : Nat) :
      Reachable log → Reachable (handAnswer session life question log).1
  | notify (log : List NoticeRow) (l : Option Nat) (id : Option String) (text : String)
      (maxNotices maxLength : Option Nat) : Reachable log → (l = some (life log) ∨ closed log = true) →
      Reachable (notify l id text maxNotices maxLength log).1

/-- The rows that handed `session` a notice, at any point. -/
def rows (session : String) : List NoticeRow → Nat
  | [] => 0
  | .handed s _ _ :: rest => (if s == session then 1 else 0) + rows session rest
  | _ :: rest => rows session rest

/-! ## Counts over appended rows -/

@[simp] theorem sentCount_append (a b : List NoticeRow) : sentCount (a ++ b) = sentCount a + sentCount b := by
  induction a with
  | nil => simp [sentCount]
  | cons row rest ih => cases row <;> simp [sentCount, ih] <;> omega

@[simp] theorem life_append (a b : List NoticeRow) : life (a ++ b) = life a + life b := by
  induction a with
  | nil => simp [life]
  | cons row rest ih => cases row <;> simp [life, ih] <;> omega

@[simp] theorem handedTo_append (session : String) (a b : List NoticeRow) :
    handedTo session (a ++ b) = handedTo session a ++ handedTo session b := by
  induction a with
  | nil => simp [handedTo]
  | cons row rest ih => cases row <;> simp [handedTo, ih]

@[simp] theorem rows_append (session : String) (a b : List NoticeRow) :
    rows session (a ++ b) = rows session a + rows session b := by
  induction a with
  | nil => simp [rows]
  | cons row rest ih => cases row <;> simp [rows, ih] <;> omega

@[simp] theorem handings_append (session : String) (point : NoticePoint) (a b : List NoticeRow) :
    handings session point (a ++ b) = handings session point a + handings session point b := by
  induction a with
  | nil => simp [handings]
  | cons row rest ih => cases row <;> simp [handings, ih] <;> omega

theorem closed_append_row (log : List NoticeRow) (row : NoticeRow) :
    closed (log ++ [row]) = ends (closed log) row := by
  simp [closed, List.foldl_append]

theorem handings_le_rows (session : String) (point : NoticePoint) (log : List NoticeRow) :
    handings session point log ≤ rows session log := by
  induction log with
  | nil => simp [handings, rows]
  | cons row rest ih =>
    cases row with
    | handed s p numbers =>
      simp only [handings, rows]
      by_cases same : s = session <;> by_cases at_ : p = point <;> simp [same, at_] <;> omega
    | _ => simpa [handings, rows] using ih

/-! ## The notices and their lives -/

theorem noticesFrom_append (first : Nat) (a b : List NoticeRow) :
    noticesFrom first (a ++ b) = noticesFrom first a ++ noticesFrom (first + life a) b := by
  induction a generalizing first with
  | nil => simp [noticesFrom, life]
  | cons row rest ih =>
    cases row with
    | reopened =>
      simp only [List.cons_append, noticesFrom, life, ih]
      rw [show first + 1 + life rest = first + (life rest + 1) by omega]
    | _ => simp [noticesFrom, life, ih]

theorem length_noticesFrom (first : Nat) (log : List NoticeRow) : (noticesFrom first log).length = sentCount log := by
  induction log generalizing first with
  | nil => simp [noticesFrom, sentCount]
  | cons row rest ih => cases row <;> simp [noticesFrom, sentCount, ih]

/-- A notice's life is at least the life of the log's first row and at most its last's. -/
theorem noticesFrom_lives (first : Nat) (log : List NoticeRow) :
    ∀ notice ∈ noticesFrom first log, first ≤ notice.life ∧ notice.life ≤ first + life log := by
  induction log generalizing first with
  | nil => simp [noticesFrom]
  | cons row rest ih =>
    cases row with
    | sent sender text =>
      intro notice held
      simp only [noticesFrom, List.mem_cons] at held
      rcases held with is | held
      · subst is; simp
      · have := ih first notice held; simp only [life]; omega
    | reopened =>
      intro notice held
      have := ih (first + 1) notice held
      simp only [life]; omega
    | _ =>
      intro notice held
      have := ih first notice held
      simp only [life]; omega

theorem notices_append (a b : List NoticeRow) : notices (a ++ b) = notices a ++ noticesFrom (life a) b := by
  simp [notices, noticesFrom_append]

theorem eligibleIn_ge {life : Nat} {log : List NoticeRow} {n : Nat} (ge : sentCount log ≤ n) :
    eligibleIn life log n = false := by
  unfold eligibleIn notices
  rw [List.getElem?_eq_none (by rw [length_noticesFrom]; exact ge)]

/-- Only a notice that was sent is eligible. -/
theorem eligibleIn_lt {life : Nat} {log : List NoticeRow} {n : Nat} (h : eligibleIn life log n = true) :
    n < sentCount log := by
  by_cases lt : n < sentCount log
  · exact lt
  · rw [eligibleIn_ge (by omega)] at h; contradiction

/-- Whether a notice is eligible in a life does not change as rows are appended. -/
theorem eligibleIn_append {a : List NoticeRow} (b : List NoticeRow) (life : Nat) {n : Nat} (lt : n < sentCount a) :
    eligibleIn life (a ++ b) n = eligibleIn life a n := by
  unfold eligibleIn
  rw [notices_append, List.getElem?_append_left (by rw [notices, length_noticesFrom]; exact lt)]

/-- Rows that send no notice change no notice's eligibility. -/
theorem eligibleIn_quiet (log extra : List NoticeRow) (quiet : sentCount extra = 0) (life : Nat) :
    eligibleIn life (log ++ extra) = eligibleIn life log := by
  funext n
  by_cases lt : n < sentCount log
  · exact eligibleIn_append extra life lt
  · rw [eligibleIn_ge (by simp [quiet]; omega), eligibleIn_ge (by omega)]

/-- A notice eligible in the life after the current one is eligible in the current one: it
is a person's. -/
theorem eligibleIn_next (log : List NoticeRow) (n : Nat) (h : eligibleIn (life log + 1) log n = true) :
    eligibleIn (life log) log n = true := by
  unfold eligibleIn at h ⊢
  split at h
  · rename_i notice found
    have held : notice ∈ notices log := List.mem_of_getElem? found
    have := (noticesFrom_lives 0 log notice held).2
    rcases notice with ⟨sender, l, answers⟩
    cases sender <;> simp_all [Notice.eligible] <;> omega
  · contradiction

/-- Whether notice `n` of `log` answers no question: every notice but an answer. A number no
notice has does not. -/
def plainIn (log : List NoticeRow) (n : Nat) : Bool :=
  match (notices log)[n]? with
  | some notice => notice.answers.isNone
  | none => false

/-- In the first life, before any reopen, every notice sent that answers no question is
eligible. -/
theorem eligibleIn_first_life (log : List NoticeRow) (first : life log = 0) (n : Nat) :
    eligibleIn 0 log n = (decide (n < sentCount log) && plainIn log n) := by
  by_cases lt : n < sentCount log
  · unfold eligibleIn plainIn
    have long : n < (notices log).length := by rw [notices, length_noticesFrom]; exact lt
    rw [List.getElem?_eq_getElem long]
    have held : (notices log)[n] ∈ notices log := List.getElem_mem long
    have := (noticesFrom_lives 0 log _ held).2
    rcases notice : (notices log)[n] with ⟨sender, l, answers⟩
    rw [notice, first] at this
    change l ≤ 0 + 0 at this
    cases sender <;> simp [Notice.eligible, lt] <;> omega
  · rw [eligibleIn_ge (by omega)]; simp [lt]

theorem mem_eligible {life : Nat} {log : List NoticeRow} {n : Nat} :
    n ∈ eligible life log ↔ eligibleIn life log n = true := by
  unfold eligible
  rw [List.mem_filter, List.mem_range]
  exact ⟨fun h => h.2, fun h => ⟨eligibleIn_lt h, h⟩⟩

/-! ## Each change appends at most one row -/

theorem send_appends (sender : NoticeSender) (text : String) (maxNotices maxLength : Option Nat) (log : List NoticeRow) :
    (send sender text maxNotices maxLength log).1 = log ∨ ∃ row, (send sender text maxNotices maxLength log).1 = log ++ [row] := by
  unfold send
  split
  · exact .inr ⟨_, rfl⟩
  · cases sender
    · exact .inl rfl
    · exact .inr ⟨_, rfl⟩

theorem notify_appends (l : Option Nat) (id : Option String) (text : String) (maxNotices maxLength : Option Nat)
    (log : List NoticeRow) :
    (notify l id text maxNotices maxLength log).1 = log ∨ ∃ row, (notify l id text maxNotices maxLength log).1 = log ++ [row] := by
  unfold notify
  split
  · split
    · exact .inl rfl
    · exact .inr ⟨_, rfl⟩
  · split
    · exact .inr ⟨_, rfl⟩
    · exact .inr ⟨_, rfl⟩

/-- A notice of flow code with an id leaves the log as it is, appends a refusal of flow code
that answers no question, or, when `send` would send it, appends it as sent with its id. -/
theorem notify_shapes (l : Option Nat) (id : Option String) (text : String) (maxNotices maxLength : Option Nat)
    (log : List NoticeRow) :
    (notify l id text maxNotices maxLength log).1 = log
    ∨ (∃ reason recorded length, (notify l id text maxNotices maxLength log).1
        = log ++ [.refused reason recorded length none id])
    ∨ (refusal text maxNotices maxLength log = none
        ∧ (notify l id text maxNotices maxLength log).1 = log ++ [.sent .flow text none id]) := by
  unfold notify
  split
  · split
    · exact .inl rfl
    · exact .inr (.inl ⟨_, _, _, rfl⟩)
  · split
    · rename_i accepted; exact .inr (.inr ⟨accepted, rfl⟩)
    · exact .inr (.inl ⟨_, _, _, rfl⟩)

/-- A notice of flow code with an id neither ends a life nor begins one. -/
theorem notify_closed (l : Option Nat) (id : Option String) (text : String) (maxNotices maxLength : Option Nat)
    (log : List NoticeRow) : closed (notify l id text maxNotices maxLength log).1 = closed log := by
  rcases notify_shapes l id text maxNotices maxLength log with same | ⟨_, _, _, more⟩ | ⟨_, more⟩
  · rw [same]
  · rw [more, closed_append_row]; rfl
  · rw [more, closed_append_row]; rfl

theorem notify_life (l : Option Nat) (id : Option String) (text : String) (maxNotices maxLength : Option Nat)
    (log : List NoticeRow) : life (notify l id text maxNotices maxLength log).1 = life log := by
  rcases notify_shapes l id text maxNotices maxLength log with same | ⟨_, _, _, more⟩ | ⟨_, more⟩
  · rw [same]
  · rw [more]; simp [life]
  · rw [more]; simp [life]

theorem take_appends (session : String) (point : NoticePoint) (log : List NoticeRow) :
    (take session point log).1 = log ∨ ∃ row, (take session point log).1 = log ++ [row] := by
  unfold take
  split
  · exact .inl rfl
  · dsimp only
    split
    · exact .inl rfl
    · exact .inr ⟨_, rfl⟩

theorem close_appends (log : List NoticeRow) : close log = log ∨ ∃ row, close log = log ++ [row] := by
  unfold close
  split
  · exact .inl rfl
  · exact .inr ⟨_, rfl⟩

theorem reopen_appends (log : List NoticeRow) : reopen log = log ∨ ∃ row, reopen log = log ++ [row] := by
  unfold reopen
  split
  · exact .inr ⟨_, rfl⟩
  · exact .inl rfl

theorem sendAnswer_appends (life question : Nat) (text : String) (ended : Bool) (log : List NoticeRow) :
    (sendAnswer life question text ended log).1 = log ∨ ∃ row, (sendAnswer life question text ended log).1 = log ++ [row] := by
  unfold sendAnswer
  split
  · exact .inl rfl
  · split
    · exact .inr ⟨_, rfl⟩
    · exact .inr ⟨_, rfl⟩

theorem handAnswer_appends (session : String) (life question : Nat) (log : List NoticeRow) :
    (handAnswer session life question log).1 = log ∨ ∃ row, (handAnswer session life question log).1 = log ++ [row] := by
  unfold handAnswer
  split
  · exact .inl rfl
  · split
    · exact .inl rfl
    · split
      · exact .inl rfl
      · exact .inr ⟨_, rfl⟩

theorem Reachable.drop_last_of {log₀ next : List NoticeRow} (h : Reachable log₀)
    (ih : ∀ {log : List NoticeRow} {row : NoticeRow}, log₀ = log ++ [row] → Reachable log)
    (grows : next = log₀ ∨ ∃ row, next = log₀ ++ [row]) :
    ∀ {log : List NoticeRow} {row : NoticeRow}, next = log ++ [row] → Reachable log := by
  intro log row is
  rcases grows with same | ⟨added, more⟩
  · exact ih (same ▸ is)
  · rw [more] at is
    obtain ⟨rfl, -⟩ := List.append_inj' is rfl
    exact h

theorem Reachable.drop_last {next : List NoticeRow} (h : Reachable next) :
    ∀ {log : List NoticeRow} {row : NoticeRow}, next = log ++ [row] → Reachable log := by
  induction h with
  | empty => intro log row is; simp at is
  | send log sender text maxNotices maxLength h ih => exact h.drop_last_of ih (send_appends sender text maxNotices maxLength log)
  | take log session point h ih => exact h.drop_last_of ih (take_appends session point log)
  | close log h ih => exact h.drop_last_of ih (close_appends log)
  | reopen log h ih => exact h.drop_last_of ih (reopen_appends log)
  | sendAnswer log life question text ended h ih => exact h.drop_last_of ih (sendAnswer_appends life question text ended log)
  | handAnswer log session life question h ih => exact h.drop_last_of ih (handAnswer_appends session life question log)
  | notify log l id text maxNotices maxLength h _ ih =>
    exact h.drop_last_of ih (notify_appends l id text maxNotices maxLength log)

/-- Every prefix of a reached log is reached: what is proved of the current life of every
reached log holds of each earlier life as it ended. -/
theorem Reachable.prefix {a b : List NoticeRow} (h : Reachable (a ++ b)) : Reachable a := by
  induction b generalizing a with
  | nil => simpa using h
  | cons row rest ih =>
    have : Reachable ((a ++ [row]) ++ rest) := by simpa using h
    exact (ih this).drop_last rfl

/-! ## What each session was handed -/

/-- What every log the notices reach keeps, for each session: for a count `k` of the notices
sent, the session was handed only notices below `k`, in increasing order, and of the notices
eligible in the current life, exactly those below `k`, by at most `k` rows. -/
def Prefixes (log : List NoticeRow) : Prop :=
  ∀ session, ∃ k, k ≤ sentCount log ∧
    (handedTo session log).Pairwise (· < ·) ∧
    (∀ n ∈ handedTo session log, n < k) ∧
    (handedTo session log).filter (eligibleIn (life log) log) = (List.range k).filter (eligibleIn (life log) log) ∧
    rows session log ≤ k

theorem range_split (k n : Nat) (le : k ≤ n) : List.range n = List.range k ++ List.range' k (n - k) := by
  rw [List.range_eq_range', List.range_eq_range']
  have := List.range'_append (s := 0) (m := k) (n := n - k) (step := 1)
  simp only [Nat.zero_add, Nat.one_mul] at this
  rw [this]
  congr 1
  omega

/-- Rows that send no notice, begin no life and hand nothing keep what each session was
handed. -/
theorem Prefixes.quiet {log : List NoticeRow} (h : Prefixes log) (extra : List NoticeRow)
    (lives : life extra = 0)
    (hands : ∀ session, handedTo session extra = [] ∧ rows session extra = 0) :
    Prefixes (log ++ extra) := by
  intro session
  obtain ⟨k, le, increasing, below, same, few⟩ := h session
  obtain ⟨none_, no_rows⟩ := hands session
  have congr_ : ∀ l : List Nat, (∀ n ∈ l, n < k) →
      l.filter (eligibleIn (life log) (log ++ extra)) = l.filter (eligibleIn (life log) log) := by
    intro l small
    apply List.filter_congr
    intro n held
    exact eligibleIn_append extra (life log) (by have := small n held; omega)
  refine ⟨k, by simp; omega, by simpa [none_] using increasing, by simpa [none_] using below, ?_, by simp [no_rows]; omega⟩
  simp only [handedTo_append, none_, List.append_nil, life_append, lives, Nat.add_zero]
  rw [congr_ _ below, congr_ _ (fun n held => List.mem_range.mp held), same]

/-- A new life keeps what each session was handed: a notice eligible in it and sent before it
is a person's, eligible in the life before. -/
theorem Prefixes.next {log : List NoticeRow} (h : Prefixes log) : Prefixes (log ++ [.reopened]) := by
  intro session
  obtain ⟨k, le, increasing, below, same, few⟩ := h session
  have narrow : ∀ l : List Nat,
      l.filter (eligibleIn (life log + 1) log) = (l.filter (eligibleIn (life log) log)).filter (eligibleIn (life log + 1) log) := by
    intro l
    rw [List.filter_filter]
    apply List.filter_congr
    intro n _
    cases later : eligibleIn (life log + 1) log n
    · rfl
    · simp [eligibleIn_next log n later]
  refine ⟨k, by simp [sentCount]; omega, by simpa [handedTo] using increasing, by simpa [handedTo] using below, ?_,
    by simpa [rows] using few⟩
  simp only [handedTo_append, handedTo, List.append_nil, life_append, life, Nat.zero_add,
    eligibleIn_quiet log [.reopened] (by simp [sentCount])]
  rw [narrow, same, ← narrow]

/-- A take that hands a session something keeps what each session was handed: it hands the
notices eligible in the current life from the session's count on. -/
theorem Prefixes.hand {log : List NoticeRow} (h : Prefixes log) (session : String) (point : NoticePoint)
    (nonempty : (pending session log).isEmpty = false) :
    Prefixes (log ++ [.handed session point (pending session log)]) := by
  have quiet := eligibleIn_quiet log [.handed session point (pending session log)] (by simp [sentCount])
  intro other
  obtain ⟨k, le, increasing, below, same, few⟩ := h other
  by_cases is : session = other
  · subst is
    have all_eligible : ∀ n ∈ pending session log, eligibleIn (life log) log n = true := by
      intro n held
      unfold pending at held
      exact mem_eligible.mp (List.mem_filter.mp held).1
    have from_k : ∀ n ∈ pending session log, k ≤ n := by
      intro n held
      have new : (handedTo session log).contains n = false := by
        unfold pending at held
        simpa using (List.mem_filter.mp held).2
      by_cases lt : n < k
      · have : n ∈ (List.range k).filter (eligibleIn (life log) log) :=
          List.mem_filter.mpr ⟨List.mem_range.mpr lt, all_eligible n held⟩
        rw [← same] at this
        have := (List.mem_filter.mp this).1
        simp [this] at new
      · omega
    have is_ : pending session log = (List.range' k (sentCount log - k)).filter (eligibleIn (life log) log) := by
      unfold pending eligible
      rw [range_split k (sentCount log) le, List.filter_append, List.filter_append]
      have gone : ((List.range k).filter (eligibleIn (life log) log)).filter
          (fun n => !(handedTo session log).contains n) = [] := by
        rw [List.filter_eq_nil_iff]
        intro n held
        rw [← same] at held
        simp [(List.mem_filter.mp held).1]
      have kept : ((List.range' k (sentCount log - k)).filter (eligibleIn (life log) log)).filter
          (fun n => !(handedTo session log).contains n) = (List.range' k (sentCount log - k)).filter (eligibleIn (life log) log) := by
        rw [List.filter_eq_self]
        intro n held
        have := (List.mem_range'_1).mp (List.mem_filter.mp held).1
        have : n ∉ handedTo session log := fun handed => by have := below n handed; omega
        simpa using this
      rw [gone, kept, List.nil_append]
    have more : k < sentCount log := by
      cases gap : pending session log with
      | nil => rw [gap] at nonempty; contradiction
      | cons n _ =>
        have := List.mem_range'_1.mp (List.mem_filter.mp (is_ ▸ gap ▸ List.mem_cons_self : n ∈ _)).1
        omega
    refine ⟨sentCount log, by simp, ?_, ?_, ?_, by simp [rows]; omega⟩
    · simp only [handedTo_append, handedTo, beq_self_eq_true, ↓reduceIte, List.append_nil]
      rw [List.pairwise_append]
      refine ⟨increasing, ?_, ?_⟩
      · unfold pending eligible
        exact (List.pairwise_lt_range.filter _).filter _
      · intro a handed b fresh
        have := below a handed
        have := from_k b fresh
        omega
    · intro n held
      simp only [handedTo_append, handedTo, beq_self_eq_true, ↓reduceIte, List.append_nil, List.mem_append] at held
      rcases held with handed | fresh
      · have := below n handed; omega
      · exact eligibleIn_lt (all_eligible n fresh)
    · simp only [handedTo_append, handedTo, beq_self_eq_true, ↓reduceIte, List.append_nil, life_append, life,
        Nat.add_zero, quiet, List.filter_append, same]
      rw [range_split k (sentCount log) le, List.filter_append, List.filter_eq_self.mpr all_eligible, is_]
  · have other_ : (session == other) = false := by simpa using is
    refine ⟨k, by simp; omega, ?_, ?_, ?_, ?_⟩
    · simpa [handedTo, other_] using increasing
    · simpa [handedTo, other_] using below
    · simp only [handedTo_append, handedTo, other_, Bool.false_eq_true, ↓reduceIte, List.append_nil, life_append, life,
        Nat.add_zero, quiet]
      exact same
    · simp [rows, other_]; omega

theorem Prefixes.send {log : List NoticeRow} (h : Prefixes log) (sender : NoticeSender) (text : String)
    (maxNotices maxLength : Option Nat) : Prefixes (send sender text maxNotices maxLength log).1 := by
  unfold Notices.send
  split
  · exact h.quiet _ (by simp [life]) (fun _ => by simp [handedTo, rows])
  · unfold refuse
    cases sender
    · exact h
    · exact h.quiet _ (by simp [life]) (fun _ => by simp [handedTo, rows])

theorem Prefixes.take {log : List NoticeRow} (h : Prefixes log) (session : String) (point : NoticePoint) :
    Prefixes (take session point log).1 := by
  unfold Notices.take
  split
  · exact h
  · dsimp only
    split
    · exact h
    · rename_i nonempty
      exact h.hand session point (by simpa using nonempty)

theorem Prefixes.close {log : List NoticeRow} (h : Prefixes log) : Prefixes (close log) := by
  unfold Notices.close
  split
  · exact h
  · exact h.quiet _ (by simp [life]) (fun _ => by simp [handedTo, rows])

theorem Prefixes.reopen {log : List NoticeRow} (h : Prefixes log) : Prefixes (reopen log) := by
  unfold Notices.reopen
  split
  · exact h.next
  · exact h

theorem Prefixes.sendAnswer {log : List NoticeRow} (h : Prefixes log) (life question : Nat) (text : String) (ended : Bool) :
    Prefixes (sendAnswer life question text ended log).1 := by
  unfold Notices.sendAnswer
  split
  · exact h
  · split
    · exact h.quiet _ (by simp [Notices.life]) (fun _ => by simp [handedTo, rows])
    · exact h.quiet _ (by simp [Notices.life]) (fun _ => by simp [handedTo, rows])

theorem Prefixes.handAnswer {log : List NoticeRow} (h : Prefixes log) (session : String) (life question : Nat) :
    Prefixes (handAnswer session life question log).1 := by
  unfold Notices.handAnswer
  split
  · exact h
  · split
    · exact h
    · split
      · exact h
      · exact h.quiet _ (by simp [Notices.life]) (fun _ => by simp [handedTo, rows])

theorem Prefixes.notify {log : List NoticeRow} (h : Prefixes log) (l : Option Nat) (id : Option String) (text : String)
    (maxNotices maxLength : Option Nat) : Prefixes (notify l id text maxNotices maxLength log).1 := by
  rcases notify_shapes l id text maxNotices maxLength log with same | ⟨_, _, _, added⟩ | ⟨_, added⟩
  · rw [same]; exact h
  · rw [added]; exact h.quiet _ (by simp [life]) (fun _ => by simp [handedTo, rows])
  · rw [added]; exact h.quiet _ (by simp [life]) (fun _ => by simp [handedTo, rows])

theorem Reachable.prefixes {log : List NoticeRow} (h : Reachable log) : Prefixes log := by
  induction h with
  | empty => intro session; exact ⟨0, Nat.le_refl _, by simp [handedTo], by simp [handedTo], by simp [handedTo], Nat.le_refl _⟩
  | send log sender text maxNotices maxLength _ ih => exact ih.send sender text maxNotices maxLength
  | take log session point _ ih => exact ih.take session point
  | close log _ ih => exact ih.close
  | reopen log _ ih => exact ih.reopen
  | sendAnswer log life question text ended _ ih => exact ih.sendAnswer life question text ended
  | handAnswer log session life question _ ih => exact ih.handAnswer session life question
  | notify log l id text maxNotices maxLength _ _ ih => exact ih.notify l id text maxNotices maxLength

/-- The numbers handed to a session increase. -/
theorem Reachable.handed_increasing {log : List NoticeRow} (h : Reachable log) (session : String) :
    (handedTo session log).Pairwise (· < ·) := by
  obtain ⟨_, _, increasing, _⟩ := h.prefixes session
  exact increasing

/-- No notice is handed to one session twice. -/
theorem Reachable.handed_nodup {log : List NoticeRow} (h : Reachable log) (session : String) :
    (handedTo session log).Nodup :=
  (h.handed_increasing session).imp Nat.ne_of_lt

/-- Of the notices eligible in the current life, a session was handed the first ones, in the
order they were sent: none twice, and none passed over for a later one. -/
theorem Reachable.handed_prefix_life {log : List NoticeRow} (h : Reachable log) (session : String) :
    (handedTo session log).filter (eligibleIn (life log) log) <+: eligible (life log) log := by
  obtain ⟨k, le, _, _, same, _⟩ := h.prefixes session
  rw [same]
  unfold eligible
  rw [range_split k (sentCount log) le, List.filter_append]
  exact List.prefix_append _ _

/-! ## Each number was handed in a life it is eligible in -/

/-- What every log the notices reach keeps: every number handed at a row was eligible in the
life of that row. -/
def HandedEligible (log : List NoticeRow) : Prop :=
  ∀ before after session point numbers, log = before ++ .handed session point numbers :: after →
    ∀ n ∈ numbers, eligibleIn (life before) log n = true

theorem split_last {before after log : List NoticeRow} {row last : NoticeRow}
    (is : before ++ row :: after = log ++ [last]) :
    (before = log ∧ row = last ∧ after = []) ∨ ∃ rest, after = rest ++ [last] ∧ log = before ++ row :: rest := by
  rcases List.append_eq_append_iff.mp is with ⟨middle, at_log, tail⟩ | ⟨middle, at_before, tail⟩
  · cases middle with
    | nil => simp at at_log tail; exact .inl ⟨at_log.symm, tail⟩
    | cons first rest =>
      simp only [List.cons_append, List.cons.injEq] at tail
      obtain ⟨rfl, rfl⟩ := tail
      exact .inr ⟨rest, rfl, at_log⟩
  · cases middle with
    | nil => simp at at_before tail; exact .inl ⟨at_before, tail.1.symm, tail.2⟩
    | cons first rest => simp at tail

theorem HandedEligible.append {log : List NoticeRow} (h : HandedEligible log) (row : NoticeRow)
    (fits : ∀ session point numbers, row = .handed session point numbers → ∀ n ∈ numbers, eligibleIn (life log) log n = true) :
    HandedEligible (log ++ [row]) := by
  intro before after session point numbers is n held
  rcases split_last is.symm with ⟨rfl, rfl, rfl⟩ | ⟨rest, rfl, earlier⟩
  · have := fits session point numbers rfl n held
    rw [eligibleIn_append _ _ (eligibleIn_lt this)]
    exact this
  · have := h before rest session point numbers earlier n held
    rw [eligibleIn_append _ _ (eligibleIn_lt this)]
    exact this

theorem Reachable.handedEligible {log : List NoticeRow} (h : Reachable log) : HandedEligible log := by
  induction h with
  | empty => intro before after _ _ _ is; simp at is
  | send log sender text maxNotices maxLength _ ih =>
    unfold Notices.send
    split
    · exact ih.append _ (by intro _ _ _ is; cases is)
    · unfold refuse
      cases sender
      · exact ih
      · exact ih.append _ (by intro _ _ _ is; cases is)
  | take log session point _ ih =>
    unfold Notices.take
    split
    · exact ih
    · dsimp only
      split
      · exact ih
      · refine ih.append _ ?_
        intro _ _ numbers is n held
        cases is
        unfold pending at held
        exact mem_eligible.mp (List.mem_filter.mp held).1
  | close log _ ih =>
    unfold Notices.close
    split
    · exact ih
    · exact ih.append _ (by intro _ _ _ is; cases is)
  | reopen log _ ih =>
    unfold Notices.reopen
    split
    · exact ih.append _ (by intro _ _ _ is; cases is)
    · exact ih
  | sendAnswer log life question text ended _ ih =>
    unfold Notices.sendAnswer
    split
    · exact ih
    · split
      · exact ih.append _ (by intro _ _ _ is; cases is)
      · exact ih.append _ (by intro _ _ _ is; cases is)
  | handAnswer log session life question _ ih =>
    unfold Notices.handAnswer
    split
    · exact ih
    · split
      · exact ih
      · split
        · exact ih
        · exact ih.append _ (by intro _ _ _ is; cases is)
  | notify log l id text maxNotices maxLength _ _ ih =>
    rcases notify_shapes l id text maxNotices maxLength log with same | ⟨_, _, _, added⟩ | ⟨_, added⟩
    · rw [same]; exact ih
    · rw [added]; exact ih.append _ (by intro _ _ _ is; cases is)
    · rw [added]; exact ih.append _ (by intro _ _ _ is; cases is)

/-- Every number handed to a session at a row was eligible in the life of that row. -/
theorem Reachable.handed_eligible {log before after : List NoticeRow} {session : String} {point : NoticePoint}
    {numbers : List Nat} (h : Reachable log) (is : log = before ++ .handed session point numbers :: after)
    {n : Nat} (held : n ∈ numbers) : eligibleIn (life before) log n = true :=
  h.handedEligible before after session point numbers is n held

/-- A notice of flow code is handed only in the life it was sent in: never in a later life,
where flow code that ran again sent its notices again. -/
theorem Reachable.no_stale_flow {log before after : List NoticeRow} {session : String} {point : NoticePoint}
    {numbers : List Nat} (h : Reachable log) (is : log = before ++ .handed session point numbers :: after)
    {n : Nat} (held : n ∈ numbers) {sent : Nat} {answers : Option (Nat × Nat)}
    (flow : (notices log)[n]? = some ⟨.flow, sent, answers⟩) : sent = life before := by
  have := h.handed_eligible is held
  unfold eligibleIn at this
  rw [flow] at this
  simp only [Notice.eligible, Bool.and_eq_true, beq_iff_eq] at this
  exact this.2

/-- A number handed to a session was handed at a row of the log. -/
theorem mem_handedTo {session : String} {log : List NoticeRow} {n : Nat} (held : n ∈ handedTo session log) :
    ∃ before point numbers after, log = before ++ .handed session point numbers :: after ∧ n ∈ numbers := by
  induction log with
  | nil => simp [handedTo] at held
  | cons row rest ih =>
    by_cases handing : ∃ s p numbers, row = .handed s p numbers
    · obtain ⟨s, p, numbers, rfl⟩ := handing
      simp only [handedTo, List.mem_append] at held
      rcases held with here | later
      · by_cases same : s = session
        · subst same
          exact ⟨[], p, numbers, rest, rfl, by simpa using here⟩
        · simp [same] at here
      · obtain ⟨before, point, ns, after, is, mem⟩ := ih later
        exact ⟨.handed s p numbers :: before, point, ns, after, by simp [is], mem⟩
    · have skip : handedTo session (row :: rest) = handedTo session rest := by
        cases row with
        | handed s p numbers => exact absurd ⟨s, p, numbers, rfl⟩ handing
        | _ => rfl
      rw [skip] at held
      obtain ⟨before, point, ns, after, is, mem⟩ := ih held
      exact ⟨row :: before, point, ns, after, by simp [is], mem⟩

/-- In the first life, the notices handed to a session are the first ones sent that answer no
question, in the order they were sent: none twice, and none passed over for a later one. -/
theorem Reachable.handed_prefix {log : List NoticeRow} (h : Reachable log) (first : life log = 0) (session : String) :
    ∃ k, k ≤ sentCount log ∧ handedTo session log = (List.range k).filter (plainIn log) := by
  obtain ⟨k, le, _, below, same, _⟩ := h.prefixes session
  refine ⟨k, le, ?_⟩
  rw [first] at same
  have all : ∀ l : List Nat, (∀ n ∈ l, n < k) → l.filter (eligibleIn 0 log) = l.filter (plainIn log) := by
    intro l small
    apply List.filter_congr
    intro n held
    rw [eligibleIn_first_life log first]
    have := small n held
    simp only [Bool.and_eq_right_iff_imp, decide_eq_true_eq]
    intro; omega
  have plain : (handedTo session log).filter (plainIn log) = handedTo session log := by
    rw [List.filter_eq_self]
    intro n held
    obtain ⟨pre, point, numbers, post, is, mem⟩ := mem_handedTo held
    have := h.handed_eligible is mem
    have lt := eligibleIn_lt this
    unfold eligibleIn at this
    unfold plainIn
    split at this
    · rename_i notice found
      rw [found]
      simp only [Notice.eligible, Bool.and_eq_true] at this
      exact this.1
    · contradiction
  rw [all _ below, plain, all _ (fun n held => List.mem_range.mp held)] at same
  exact same

/-- A session first handed notices in the current life, as a fresh hop or attempt of it is,
was handed the first notices eligible in that life, in the order sent: none twice, none of
another life's flow code, and none passed over for a later one. -/
theorem Reachable.handed_prefix_fresh {before after : List NoticeRow} (h : Reachable (before ++ after))
    (within : life after = 0) (session : String) (fresh : handedTo session before = []) :
    handedTo session (before ++ after) <+: eligible (life (before ++ after)) (before ++ after) := by
  have all : ∀ n ∈ handedTo session (before ++ after),
      eligibleIn (life (before ++ after)) (before ++ after) n = true := by
    intro n held
    rw [handedTo_append, fresh, List.nil_append] at held
    obtain ⟨pre, point, numbers, post, is, mem⟩ := mem_handedTo held
    have := h.handed_eligible (before := before ++ pre) (after := post) (by rw [is, List.append_assoc]) mem
    have lives : life pre = 0 := by
      rw [is] at within
      simp [life] at within
      omega
    simpa [lives, within] using this
  have := h.handed_prefix_life session
  rwa [List.filter_eq_self.mpr all] at this

/-! ## Takes, sends, closes and reopens -/

/-- A session that takes, while the current life goes on, holds every notice eligible in it. -/
theorem take_all (log : List NoticeRow) (session : String) (point : NoticePoint) (running : closed log = false)
    {n : Nat} (eligible_ : eligibleIn (life log) log n = true) :
    n ∈ handedTo session (take session point log).1 := by
  have waiting : n ∉ handedTo session log → n ∈ pending session log := by
    intro fresh
    unfold pending
    exact List.mem_filter.mpr ⟨mem_eligible.mpr eligible_, by simpa using fresh⟩
  unfold Notices.take
  rw [running]
  simp only [Bool.false_eq_true, ↓reduceIte]
  split
  · rename_i none_
    by_cases handed : n ∈ handedTo session log
    · exact handed
    · have := waiting handed
      rw [List.isEmpty_iff] at none_
      rw [none_] at this
      contradiction
  · simp only [handedTo_append, handedTo, beq_self_eq_true, ↓reduceIte, List.append_nil, List.mem_append]
    by_cases handed : n ∈ handedTo session log
    · exact .inl handed
    · exact .inr (waiting handed)

/-- A session handed its notices as its first round begins holds every notice eligible in the
current life: a fresh hop or attempt is handed those of its life that the sessions before it
were handed. -/
theorem start_holds (log : List NoticeRow) (session : String) (running : closed log = false)
    {n : Nat} (eligible_ : eligibleIn (life log) log n = true) :
    n ∈ handedTo session (take session .start log).1 :=
  take_all log session .start running eligible_

/-- Once the current life ended, no notice is sent: a refusal of flow code's is recorded. -/
theorem send_closed (sender : NoticeSender) (text : String) (maxNotices maxLength : Option Nat)
    (log : List NoticeRow) (ended : closed log = true) :
    send sender text maxNotices maxLength log = (refuse sender .ended text maxLength log, none) := by
  simp [Notices.send, refusal, ended]

/-- Once the current life ended, a notice of flow code with an id is refused `ended`, or `reused`
when the life its id takes effect in holds a notice of the id with another text, and recorded
with its id; or, when that life holds a notice of the id with the same text, nothing changes and
the send gives that notice's ticket. -/
theorem notify_ended (l : Option Nat) (id : Option String) (text : String) (maxNotices maxLength : Option Nat)
    (log : List NoticeRow) (ended : closed log = true) :
    (∃ reason, (reason = .ended ∨ reason = .reused) ∧ notify l id text maxNotices maxLength log
        = (log ++ [.refused reason (recorded text maxLength).1 (recorded text maxLength).2 none id], .error reason))
    ∨ ((notify l id text maxNotices maxLength log).1 = log
        ∧ ∃ l' i record, l = some l' ∧ id = some i
          ∧ named l' i log = some (record, (notify l id text maxNotices maxLength log).2)) := by
  cases l with
  | none => exact .inl ⟨.ended, .inl rfl, by simp [notify, refusal, ended]⟩
  | some l' =>
    cases id with
    | none => exact .inl ⟨.ended, .inl rfl, by simp [notify, refusal, ended]⟩
    | some i =>
      cases found : named l' i log with
      | none => exact .inl ⟨.ended, .inl rfl, by simp [notify, found, refusal, ended]⟩
      | some p =>
        obtain ⟨record, ticket⟩ := p
        by_cases same : record = recorded text maxLength
        · exact .inr ⟨by simp [notify, found, same], l', i, record, rfl, rfl, by simp [notify, found, same]⟩
        · exact .inl ⟨.reused, .inr rfl, by simp [notify, found, same]⟩

/-- Once the current life ended, no notice is handed. -/
theorem take_closed (log : List NoticeRow) (session : String) (point : NoticePoint) (ended : closed log = true) :
    take session point log = (log, []) := by
  simp [Notices.take, ended]

/-- A notice that is not refused is numbered by the notices sent before it. -/
theorem send_number (sender : NoticeSender) (text : String) (maxNotices maxLength : Option Nat)
    (log : List NoticeRow) (accepted : refusal text maxNotices maxLength log = none) :
    (send sender text maxNotices maxLength log).2 = some (sentCount log) := by
  simp [Notices.send, accepted]

/-- With no cap, a notice is refused only once the current life ended. -/
theorem refusal_uncapped (text : String) (log : List NoticeRow) (running : closed log = false) :
    refusal text none none log = none := by
  simp [refusal, running]

/-- A new life goes on: it has not ended. -/
theorem reopen_opens (log : List NoticeRow) : closed (reopen log) = false := by
  unfold Notices.reopen
  split
  · rw [closed_append_row]; rfl
  · rename_i open_
    simpa using open_

/-- A new life accepts notices again, numbered after those of the earlier lives. -/
theorem send_reopen (sender : NoticeSender) (text : String) (log : List NoticeRow) :
    (send sender text none none (reopen log)).2 = some (sentCount log) := by
  rw [send_number _ _ _ _ _ (refusal_uncapped text _ (reopen_opens log))]
  unfold Notices.reopen
  split <;> simp [sentCount]

/-- A round of a Python task's iteration hands what a take at `asked` hands. -/
theorem ask_take (session : String) (log : List NoticeRow) :
    (ask session log).1 = (take session .asked log).1 ∧ (ask session log).2.1 = (take session .asked log).2 := by
  unfold ask
  split
  · rename_i ended
    simp [take_closed log session .asked ended]
  · simp

/-- The iteration of a Python task ends exactly when the current life ended. -/
theorem ask_ends (session : String) (log : List NoticeRow) : (ask session log).2.2 = closed log := by
  unfold ask
  split
  · rename_i ended; exact ended.symm
  · rename_i open_; simpa using open_

/-- A cancel of a running Python task closes its log, so the iteration ends and the function
can return. -/
theorem ask_close (session : String) (log : List NoticeRow) : (ask session (close log)).2.2 = true := by
  rw [ask_ends]
  unfold Notices.close
  split
  · assumption
  · rw [closed_append_row]; rfl

theorem Reachable.ask {log : List NoticeRow} (h : Reachable log) (session : String) : Reachable (ask session log).1 := by
  rw [(ask_take session log).1]
  exact .take log session .asked h

/-- Notices keep a session's agent working, when it would stop, at most once for each notice
sent: a take at `final` that hands nothing lets the agent stop. -/
theorem Reachable.final_bounded {log : List NoticeRow} (h : Reachable log) (session : String) :
    handings session .final log ≤ sentCount log := by
  obtain ⟨k, le, _, _, _, few⟩ := h.prefixes session
  have := handings_le_rows session .final log
  omega

/-! ## The first life -/

theorem foldl_ends_first_life (log : List NoticeRow) (first : life log = 0) (ended : Bool) :
    log.foldl ends ended = (ended || log.contains .closed) := by
  induction log generalizing ended with
  | nil => simp
  | cons row rest ih =>
    cases row with
    | reopened => simp [life] at first
    | closed => simp [life] at first; simp [ends, ih first]
    | _ => simp [life] at first; simp [ends, ih first]

/-- In the first life, the task ended once the log holds a `closed` row. -/
theorem closed_first_life (log : List NoticeRow) (first : life log = 0) : closed log = log.contains .closed := by
  simp [closed, foldl_ends_first_life log first]

/-- In the first life, a session's pending notices are every notice sent that answers no question
and that it was not handed yet, of any sender. -/
theorem pending_first_life (session : String) (log : List NoticeRow) (first : life log = 0) :
    pending session log
      = (List.range (sentCount log)).filter fun n => plainIn log n && !(handedTo session log).contains n := by
  unfold pending eligible
  rw [first, List.filter_filter]
  apply List.filter_congr
  intro n held
  rw [eligibleIn_first_life log first]
  simp [List.mem_range.mp held, Bool.and_comm]

/-- A person's notice under no cap is sent unless the current life ended. -/
theorem send_person (text : String) (log : List NoticeRow) :
    send .person text none none log
      = if closed log then (log, none) else (log ++ [.sent .person text none none], some (sentCount log)) := by
  by_cases ended : closed log <;> simp [Notices.send, refusal, refuse, ended]

/-- info: 'Contraagent.Notices.Reachable.handed_prefix_life' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.handed_prefix_life

end Contraagent.Notices
