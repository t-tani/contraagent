import Contraagent.Pipeline.Pipeline.Asks
import Contraagent.Pipeline.Pipeline.Held
import Contraagent.Pipeline.Pipeline.Handed
import Contraagent.Runs.Notices.Outcome
import Contraagent.Pipeline.Pipeline.Waits
import Contraagent.Dispatch.Queue.Started

/-!
# What flow code reads of a notice it sends with an id

Of the notices of flow code that a run keeps for flow code to await (`notify`, `notes`), what the
key's notices log decided of each (`outcomeOf`), in every state a run reaches. Flow code reads that
outcome as the run knows it, from the rows of the log the run read (`knownOutcome`), which is this
outcome once the run read the rows that decide it; `Pipeline/Pipeline/Known.lean` proves what flow
code reads and when a wait for it ends. Each key's notices log is a log the notices
reach (`Reachable.components`), so the theorems of `Runs/Notices/Outcome.lean` hold of it.

A life of a key's notices log holds at most one notice of each id (`Reachable.notices_once`).

Each ticket with a number that the run keeps names a notice of flow code in its key's log
(`Reachable.ticketsSent`). A later state keeps what a state decided when each key's log of the first is
the first rows of the log of the later one, and each notice of `notes` keeps its place, its key, its id,
its text and its ticket once it has one (`NotesKept`). Each step of an invocation keeps what the state
before it decided (`Reachable.steps_kept`), so an outcome that flow code read stays in every state that
keeps it (`Reachable.outcome_kept`). A resume drops `notes` and keeps each log as the first rows of the
log the next invocation begins with (`Reachable.resume_logs`), so what a log decided stays across it.

The outcome says what the log holds (`Reachable.outcome_truthful`). A notice whose ticket has the number
`n` is `handed` exactly when a `handed` row of its life names `n`, and `untaken` exactly when no row
hands `n` and its life ended. No row hands an `untaken` notice (`Reachable.untaken_unhanded`), and flow
code reads a refusal exactly of a refused ticket, which numbers no notice (`outcomeOf_refused`).

Once the queue's log tells of the end or the deferral of a task, every notice flow code sent the task
has a ticket and an outcome (`Reachable.ended_decided`). The run wrote the notices it held as it handled
that event, and the key's log is closed (`Reachable.ended_closed`).

A notice with no ticket is of a key the run holds (`holds`): the queue's log tells of no end of a
task of the key, and of no start, or the run holds a notice of the key whose append failed. Flow code
reads no outcome of such a notice (`Reachable.unticketed`). A notice while the run holds the key adds
no row (`notify_held_rows`). The run handles a `start` event, which only a pass reports, while the
key's log is open (`Reachable.start_open`): the task's `queued` event began the life before its start
(`QueuedFirst`), and the task runs after the pass, unmarked (`Contraagent.Reachable.pass_starts_run`),
so no end, deferral or cancel of the key came between. At the start, whether or not the begin of its
life of emitted rows fails, the run writes every notice it holds for the key, in the order flow code
sent them, with each id taking effect in the current life (`Reachable.start_writes`). So once the
queue's log tells of a start, every notice of the key has its ticket, before any take, unless that
append failed (`Reachable.started_placed`). A notice the run holds comes after every notice of its
key that the run wrote, so the run writes a notice it held before any notice of the key sent after it
(`Reachable.held_first`).

The run writes the notices it holds for a key in one append, which may fail while the run goes on
(`PipelineEnv.placeFails`, a full disk); then the log gains no row of them (`place_failed_noticesOf`).
At a start the log is open, so the run holds them still, with no ticket and no outcome, and holds
every later notice of the key too, to write them all in the order sent at the task's next start or
after its end; the attempt runs without them (`Reachable.start_failed`). At an end or a deferral the
life ended, and nothing can reach a session of it, so the run decides each in memory as the append
would have, against the closed log: refused `ended` or `reused`, a refusal whose row the log lacks,
or the ticket of the notice of its id that the life the id takes effect in holds. Flow code reads an
outcome of it at once (`place_failed_closed`, `ended_failed`), so `Reachable.ended_decided` holds as
before, and every outcome flow code reads is one the log supports: a refusal `ended` of a closed life,
`reused` of an id whose notice in that life has another text, or an outcome of a notice the log
holds.

Flow code may send a notice again with the same id while the run does not hold the key, the first
ticket not `reused`. When the id takes effect in the current life, or in a life that holds a notice of
the id, the second send of the same text adds no row, and flow code reads of it what it reads of the
first. With a text that the log records otherwise, the second send is refused `reused`, and the refusal
is recorded with the id (`Reachable.notify_repeat`).

Of a task a resume skipped, once the queue reported its end, the id of a notice takes effect in the life
the task's last journal row names. A notice whose id that life names with the same text adds no row and
gets that notice's ticket, whose outcome is decided; any other notice is refused, and no notice is sent
(`Reachable.skipped_notify`). That life is the life of the attempt whose record gives flow code the
task's result, and the notices it names and the outcomes it decided stay (`Invocations.skipped_life`).

A notice whose append fails changes nothing, so a later send of it is a first send
(`notifyFailed_first`). A resume drops the notices the run held, and flow code read no outcome of one
(`held_unread`).

The log decides an outcome at a step that gives the notice its ticket, or that appends to its key's
log a row that hands its number, a `closed` row or a `reopened` row (`Reachable.outcome_wakes`); the
run knows it once it read that row, and a wait for it ends in the step that lets the run know it
(`Pipeline/Pipeline/Known.lean`). Only a notice of flow code and the run's handling of a `start`, an `ended`
or a `deferred` event give tickets (`handle_notes_quiet`).

The theorems about the end of a task assume what the run's other theorems do: the ids `uuid4` made in
the current invocation, and for `Invocations.skipped_life` in the earlier ones, do not collide.
-/

namespace Contraagent

variable {cause : CancelCause}

namespace PipelineState

/-! ## Once -/

/-- In every state a run reaches, each life of each key's notices log holds at most one `sent`
row with the id `i`. -/
theorem Reachable.notices_once {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (key : Key) (l : Nat) (i : NoticeId) :
    ((Notices.placed 0 0 (s.noticesOf cfg key)).countP fun p => p.1 == l && Notices.sentWithId i p.2.2) ≤ 1 :=
  (h.components.notices key).once l i

/-! ## What a step keeps -/

/-- `t` keeps what `s` decided of the notices of flow code: each key's notices log of `s` is the
first rows of that of `t`, and each notice of `notes` of `s` is in `notes` of `t` at its place,
with its key, its id and its text, and with its ticket when it had one. -/
def NotesKept (cfg : PipelineConfig) (s t : PipelineState) : Prop :=
  (∀ key, s.noticesOf cfg key <+: t.noticesOf cfg key)
    ∧ ∀ (i : Nat) (note : FlowNotice), s.notes[i]? = some note → ∃ kept : FlowNotice, t.notes[i]? = some kept
        ∧ kept.key = note.key
        ∧ kept.id = note.id ∧ kept.text = note.text
        ∧ ∀ ticket : NoticeTicket, note.ticket = some ticket → kept.ticket = some ticket

theorem NotesKept.refl (cfg : PipelineConfig) (s : PipelineState) : NotesKept cfg s s :=
  ⟨fun _ => List.prefix_refl _, fun _ note held => ⟨note, held, rfl, rfl, rfl, fun _ is => is⟩⟩

theorem NotesKept.trans {cfg : PipelineConfig} {s t u : PipelineState} (first : NotesKept cfg s t)
    (second : NotesKept cfg t u) : NotesKept cfg s u := by
  refine ⟨fun key => (first.1 key).trans (second.1 key), fun i note held => ?_⟩
  obtain ⟨mid, at_, key, id, text, ticket⟩ := first.2 i note held
  obtain ⟨kept, at', key', id', text', ticket'⟩ := second.2 i mid at_
  exact ⟨kept, at', key'.trans key, id'.trans id, text'.trans text, fun t is => ticket' t (ticket t is)⟩

/-- Each notice of `notes` whose ticket has a number names a notice of flow code that answers no
question in its key's notices log. -/
def TicketsSent (cfg : PipelineConfig) (s : PipelineState) : Prop :=
  ∀ (i : Nat) (note : FlowNotice) (n : Nat), s.notes[i]? = some note → note.ticket = some (.ok n) →
    ∃ l, (Notices.notices (s.noticesOf cfg note.key))[n]? = some ⟨.flow, l, none⟩

/-- A step from `s` to `t` that keeps what `s` decided (`NotesKept`), and after which each ticket
with a number names a notice of flow code when each did before. -/
def NotesStep (cfg : PipelineConfig) (s t : PipelineState) : Prop :=
  NotesKept cfg s t ∧ (TicketsSent cfg s → TicketsSent cfg t)

theorem NotesStep.refl (cfg : PipelineConfig) (s : PipelineState) : NotesStep cfg s s :=
  ⟨NotesKept.refl cfg s, id⟩

theorem NotesStep.trans {cfg : PipelineConfig} {s t u : PipelineState} (first : NotesStep cfg s t)
    (second : NotesStep cfg t u) : NotesStep cfg s u :=
  ⟨first.1.trans second.1, fun sent => second.2 (first.2 sent)⟩

/-- A step that keeps `notes` and appends to each key's notices log. -/
theorem NotesStep.grows {cfg : PipelineConfig} {s t : PipelineState} (notes : t.notes = s.notes)
    (grows : ∀ key, s.noticesOf cfg key <+: t.noticesOf cfg key) : NotesStep cfg s t := by
  refine ⟨⟨grows, fun i note held => ⟨note, by rw [notes]; exact held, rfl, rfl, rfl, fun _ is => is⟩⟩,
    fun sent i note n held numbered => ?_⟩
  rw [notes] at held
  obtain ⟨l, at_⟩ := sent i note n held numbered
  exact ⟨l, Notices.notice_prefix (grows note.key) at_⟩

theorem NotesStep.same {cfg : PipelineConfig} {s t : PipelineState} (notices : t.notices = s.notices)
    (notes : t.notes = s.notes) : NotesStep cfg s t :=
  NotesStep.grows notes fun key => by
    have : t.noticesOf cfg key = s.noticesOf cfg key := by unfold noticesOf noticesLog; rw [notices]
    rw [this]
    exact List.prefix_refl _

theorem NotesStep.withNotices {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (key : Key)
    (change : List NoticeRow → List NoticeRow) (grows : ∀ log, log <+: change log) :
    NotesStep cfg s (s.withNotices cfg key change) :=
  NotesStep.grows rfl fun other => by
    rw [withNotices_noticesOf ended _ _ _ grows]
    split
    · exact grows _
    · exact List.prefix_refl _

/-- A step that appends one notice to `notes`, whose ticket, when it has a number, names a notice of
flow code of its key's log after the step, and appends to each key's notices log. -/
theorem NotesStep.append {cfg : PipelineConfig} {s t : PipelineState} (note : FlowNotice)
    (notes : t.notes = s.notes ++ [note]) (grows : ∀ key, s.noticesOf cfg key <+: t.noticesOf cfg key)
    (named : ∀ n, note.ticket = some (.ok n) →
      ∃ l, (Notices.notices (t.noticesOf cfg note.key))[n]? = some ⟨.flow, l, none⟩) :
    NotesStep cfg s t := by
  refine ⟨⟨grows, fun i old held => ⟨old, ?_, rfl, rfl, rfl, fun _ is => is⟩⟩, fun sent i x n held numbered => ?_⟩
  · rw [notes, List.getElem?_append_left (List.getElem?_eq_some_iff.mp held).1]
    exact held
  · rw [notes] at held
    by_cases lt : i < s.notes.length
    · rw [List.getElem?_append_left lt] at held
      obtain ⟨l, at_⟩ := sent i x n held numbered
      exact ⟨l, Notices.notice_prefix (grows x.key) at_⟩
    · rw [List.getElem?_append_right (Nat.le_of_not_lt lt)] at held
      cases d : i - s.notes.length with
      | zero =>
        rw [d] at held
        simp only [List.getElem?_cons_zero, Option.some.injEq] at held
        subst held
        exact named n numbered
      | succ k =>
        rw [d] at held
        simp at held

/-! ## The notices the run held, as it writes them -/

/-- What the run writes as it places the notices it holds for `key` (`placeAll`) does to each
notice of `notes`: it keeps its place; and it is the notice as it was, or a notice of `key` that had
no ticket, now with a ticket that, when it has a number, names a notice of flow code that answers no
question in the log after the writes. -/
theorem placeAll_each (life : Option Nat) (key : Key) (maxNotices maxLength : Option Nat) :
    ∀ (notes : List FlowNotice) (log : List NoticeRow),
      (placeAll life key maxNotices maxLength log notes).2.length = notes.length
      ∧ ∀ (i : Nat) (note : FlowNotice), notes[i]? = some note → ∃ placed,
          (placeAll life key maxNotices maxLength log notes).2[i]? = some placed
          ∧ (placed = note ∨ (note.key = key ∧ note.ticket = none ∧ ∃ ticket, placed = { note with ticket := some ticket }
            ∧ ∀ n, ticket = .ok n → ∃ l,
              (Notices.notices (placeAll life key maxNotices maxLength log notes).1)[n]? = some ⟨.flow, l, none⟩)) := by
  intro notes
  induction notes with
  | nil => intro log; exact ⟨rfl, fun i note held => by simp at held⟩
  | cons first rest ih =>
    intro log
    unfold placeAll
    split
    · rename_i fresh
      simp only [Bool.and_eq_true, beq_iff_eq, Option.isNone_iff_eq_none] at fresh
      obtain ⟨length, each⟩ := ih (Notices.notify life first.id first.text maxNotices maxLength log).1
      refine ⟨by simp [length], fun i note held => ?_⟩
      cases i with
      | zero =>
        simp only [List.getElem?_cons_zero, Option.some.injEq] at held
        subst held
        refine ⟨_, rfl, .inr ⟨fresh.1, fresh.2, _, rfl, fun n is => ?_⟩⟩
        obtain ⟨l₀, sent⟩ := Notices.notify_ticket_flow is
        exact ⟨l₀, Notices.notice_prefix (placeAll_grows _ _ _ _ _ _) sent⟩
      | succ i => simpa using each i note (by simpa using held)
    · obtain ⟨length, each⟩ := ih log
      refine ⟨by simp [length], fun i note held => ?_⟩
      cases i with
      | zero =>
        simp only [List.getElem?_cons_zero, Option.some.injEq] at held
        subst held
        exact ⟨_, rfl, .inl rfl⟩
      | succ i => simpa using each i note (by simpa using held)

/-- The run's decision in memory of the notices it holds for `key` (`decideAll`) gives each the ticket
that the append of them (`placeAll`) gives it. -/
theorem decideAll_placeAll (life : Option Nat) (key : Key) (maxNotices maxLength : Option Nat) :
    ∀ (notes : List FlowNotice) (log : List NoticeRow),
      decideAll life key maxNotices maxLength log notes = (placeAll life key maxNotices maxLength log notes).2 := by
  intro notes
  induction notes with
  | nil => intro log; rfl
  | cons note rest ih =>
    intro log
    by_cases fresh : (note.key == key && note.ticket.isNone) = true
    · simp only [decideAll, placeAll, fresh, ite_true, ih]
    · simp only [decideAll, placeAll, fresh, Bool.false_eq_true, ite_false, ih]

theorem decideAll_length (life : Option Nat) (key : Key) (maxNotices maxLength : Option Nat) (log : List NoticeRow)
    (notes : List FlowNotice) : (decideAll life key maxNotices maxLength log notes).length = notes.length := by
  rw [decideAll_placeAll]
  exact (placeAll_each life key maxNotices maxLength notes log).1

theorem place_noticesOf_eq {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (placed key : Key) :
    (s.place cfg placed).noticesOf cfg key = if placed = key then
      (placeAll (s.noticeLife cfg placed) placed (cfg.maxNotices placed) (cfg.maxLength placed) (s.noticesOf cfg key)
        s.notes).1
    else s.noticesOf cfg key := by
  show (s.withNotices cfg placed _).noticesOf cfg key = _
  rw [withNotices_noticesOf ended _ _ _ (placeAll_grows _ _ _ _ _)]

/-- A notice of `notes` after the run placed the notices it holds for `key` is at a place of
`notes` before. -/
theorem place_source (cfg : PipelineConfig) (s : PipelineState) (key : Key) {fails : Bool} {i : Nat}
    {placed : FlowNotice} (held : (s.place cfg key fails).notes[i]? = some placed) : ∃ note, s.notes[i]? = some note := by
  have same : (s.place cfg key fails).notes.length = s.notes.length := by
    cases fails
    · exact (placeAll_each (s.noticeLife cfg key) key (cfg.maxNotices key) (cfg.maxLength key) s.notes
        (s.noticesOf cfg key)).1
    · show (if Notices.closed (s.noticesOf cfg key) then _ else s.notes).length = _
      split
      · exact decideAll_length _ _ _ _ _ _
      · rfl
  have below : i < (s.place cfg key fails).notes.length := (List.getElem?_eq_some_iff.mp held).1
  exact ⟨_, List.getElem?_eq_getElem (by omega)⟩

/-- A notice whose ticket `Notices.notify` gives against a log whose current life ended, and which
has a number, is a notice of flow code that the log holds: the ticket of the notice of its id. -/
theorem notify_ticket_closed {l : Option Nat} {id : NoticeId} {text : String} {maxNotices maxLength : Option Nat}
    {log : List NoticeRow} {n : Nat} (ended : Notices.closed log = true)
    (h : (Notices.notify l id text maxNotices maxLength log).2 = .ok n) :
    ∃ l₀, (Notices.notices log)[n]? = some ⟨.flow, l₀, none⟩ := by
  rcases Notices.notify_ended l id text maxNotices maxLength log ended with ⟨reason, _, is⟩ | ⟨same, _⟩
  · rw [is] at h; cases h
  · obtain ⟨l₀, at_⟩ := Notices.notify_ticket_flow h
    rw [same] at at_
    exact ⟨l₀, at_⟩

/-- A log `L` whose current life ended, each notice of flow code with an id that it names in a life
being the one that `log` names, or a refusal `ended` or `reused`: `log` with the rows that notices of
flow code decided against it append. -/
def NamedFrom (log L : List NoticeRow) : Prop :=
  Notices.closed L = true ∧ ∀ l i record ticket, Notices.named l i L = some (record, ticket) →
    Notices.named l i log = some (record, ticket)
      ∨ ∃ reason, (reason = NoticeRefusal.ended ∨ reason = NoticeRefusal.reused) ∧ ticket = .error reason

/-- A notice of flow code decided against such a log keeps it such, and gets a refusal `ended` or
`reused`, or the ticket of the notice of its id that `log` holds in the life the id takes effect in. -/
theorem NamedFrom.notify {log L : List NoticeRow} (h : NamedFrom log L) (life : Option Nat) (id : NoticeId)
    (text : String) (maxNotices maxLength : Option Nat) :
    NamedFrom log (Notices.notify life id text maxNotices maxLength L).1
      ∧ ((∃ reason, (reason = NoticeRefusal.ended ∨ reason = NoticeRefusal.reused)
            ∧ (Notices.notify life id text maxNotices maxLength L).2 = .error reason)
        ∨ ∃ l record, life = some l
          ∧ Notices.named l id log = some (record, (Notices.notify life id text maxNotices maxLength L).2)) := by
  have closed : Notices.closed (Notices.notify life id text maxNotices maxLength L).1 = true := by
    rw [Notices.notify_closed]; exact h.1
  rcases Notices.notify_ended life id text maxNotices maxLength L h.1 with ⟨reason, which, is⟩
    | ⟨same, l, record, hl, found⟩
  · refine ⟨⟨closed, fun l' i' record' ticket' found' => ?_⟩, .inl ⟨reason, which, by rw [is]⟩⟩
    rw [is] at found'
    simp only at found'
    rw [Notices.named_append_row] at found'
    cases f : Notices.named l' i' L with
    | some e =>
      rw [f] at found'
      simp only [Option.some_or, Option.some.injEq] at found'
      exact h.2 _ _ _ _ (by rw [f, found'])
    | none =>
      rw [f] at found'
      simp only [Option.none_or] at found'
      simp only [Notices.namedAt] at found'
      split at found'
      · simp only [Option.some.injEq, Prod.mk.injEq] at found'
        exact .inr ⟨reason, which, found'.2.symm⟩
      · cases found'
  · rw [same]
    refine ⟨h, ?_⟩
    rcases h.2 l id record _ found with on | err
    · exact .inr ⟨l, record, hl, on⟩
    · exact .inl err

theorem decideAll_from (life : Option Nat) (key : Key) (maxNotices maxLength : Option Nat) (log : List NoticeRow) :
    ∀ (notes : List FlowNotice) (L : List NoticeRow), NamedFrom log L →
      ∀ (i : Nat) (note : FlowNotice), notes[i]? = some note → ∃ placed,
          (decideAll life key maxNotices maxLength L notes)[i]? = some placed
          ∧ (placed = note ∨ (note.key = key ∧ note.ticket = none ∧ ∃ ticket, placed = { note with ticket := some ticket }
            ∧ ((∃ reason, (reason = NoticeRefusal.ended ∨ reason = NoticeRefusal.reused) ∧ ticket = .error reason)
              ∨ ∃ l record, life = some l ∧ Notices.named l note.id log = some (record, ticket)))) := by
  intro notes
  induction notes with
  | nil => intro L _ i note held; simp at held
  | cons first rest ih =>
    intro L from_ i note held
    by_cases fresh : (first.key == key && first.ticket.isNone) = true
    · have step := from_.notify life first.id first.text maxNotices maxLength
      simp only [decideAll, fresh, ite_true]
      cases i with
      | zero =>
        simp only [List.getElem?_cons_zero, Option.some.injEq] at held
        subst held
        simp only [Bool.and_eq_true, beq_iff_eq, Option.isNone_iff_eq_none] at fresh
        exact ⟨_, rfl, .inr ⟨fresh.1, fresh.2, _, rfl, step.2⟩⟩
      | succ i => simpa using ih _ step.1 i note (by simpa using held)
    · simp only [decideAll, fresh, Bool.false_eq_true, ite_false]
      cases i with
      | zero =>
        simp only [List.getElem?_cons_zero, Option.some.injEq] at held
        subst held
        exact ⟨_, rfl, .inl rfl⟩
      | succ i => simpa using ih L from_ i note (by simpa using held)

/-- What the run's decision in memory of the notices it holds for `key` (`decideAll`), against a log
whose current life ended, does to each notice of `notes`: it keeps its place; and it is the notice as
it was, or a notice of `key` that had no ticket, now with a ticket that no row records: a refusal
`ended` or `reused`, or the ticket of the notice of its id that the life the id takes effect in holds
in the log, a notice of flow code that answers no question. -/
theorem decideAll_each (life : Option Nat) (key : Key) (maxNotices maxLength : Option Nat) (log : List NoticeRow)
    (ended : Notices.closed log = true) (notes : List FlowNotice) :
    (decideAll life key maxNotices maxLength log notes).length = notes.length
      ∧ ∀ (i : Nat) (note : FlowNotice), notes[i]? = some note → ∃ placed,
          (decideAll life key maxNotices maxLength log notes)[i]? = some placed
          ∧ (placed = note ∨ (note.key = key ∧ note.ticket = none ∧ ∃ ticket, placed = { note with ticket := some ticket }
            ∧ ((∃ reason, (reason = NoticeRefusal.ended ∨ reason = NoticeRefusal.reused) ∧ ticket = .error reason)
              ∨ ∃ l record, life = some l ∧ Notices.named l note.id log = some (record, ticket))
            ∧ ∀ n, ticket = .ok n → ∃ l, (Notices.notices log)[n]? = some ⟨.flow, l, none⟩)) := by
  refine ⟨decideAll_length _ _ _ _ _ _, fun i note held => ?_⟩
  obtain ⟨placed, at_, which⟩ := decideAll_from life key maxNotices maxLength log notes log
    ⟨ended, fun _ _ _ _ found => .inl found⟩ i note held
  refine ⟨placed, at_, which.imp_right fun ⟨its, none_, ticket, shape, how⟩ => ⟨its, none_, ticket, shape, how, ?_⟩⟩
  intro n is
  rcases how with ⟨reason, _, err⟩ | ⟨l, record, _, found⟩
  · rw [is] at err; cases err
  · rw [is] at found
    exact ⟨l, Notices.named_ok found⟩

/-- The notes after the run's place of the notices it holds for `key` whose append failed: decided in
memory when the log's current life ended, as they were otherwise. -/
theorem place_failed_notes (cfg : PipelineConfig) (s : PipelineState) (key : Key) :
    (s.place cfg key true).notes = if Notices.closed (s.noticesOf cfg key) then
      decideAll (s.noticeLife cfg key) key (cfg.maxNotices key) (cfg.maxLength key) (s.noticesOf cfg key) s.notes
    else s.notes := rfl

/-- A run's place of the notices it holds for `key` whose append failed leaves every notices log as
it was: the log gains no row of them. -/
theorem place_failed_noticesOf (cfg : PipelineConfig) (s : PipelineState) (key other : Key) :
    (s.place cfg key true).noticesOf cfg other = s.noticesOf cfg other := rfl

/-- A run's place of the notices it holds for `key` whose append failed, once the current life of the
key's notices log ended, decides each notice in memory as the append would have: it keeps the notes
that a place whose append is written keeps, each notice with the ticket the append gives it. -/
theorem place_failed_decides (cfg : PipelineConfig) (s : PipelineState) (key : Key)
    (ended : Notices.closed (s.noticesOf cfg key) = true) :
    (s.place cfg key true).notes = (s.place cfg key false).notes := by
  rw [place_failed_notes, ite_eq_left ended, decideAll_placeAll]
  rfl

theorem NotesStep.placeWritten {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (key : Key) :
    NotesStep cfg s (s.place cfg key) := by
  have logs : ∀ k, s.noticesOf cfg k <+: (s.place cfg key).noticesOf cfg k := by
    intro k
    rw [place_noticesOf_eq ended]
    split
    · exact placeAll_grows _ _ _ _ _ _
    · exact List.prefix_refl _
  have each := (placeAll_each (s.noticeLife cfg key) key (cfg.maxNotices key) (cfg.maxLength key) s.notes
    (s.noticesOf cfg key)).2
  refine ⟨⟨logs, fun i note held => ?_⟩, fun sent i placed n held numbered => ?_⟩
  · obtain ⟨placed, at_, which⟩ := each i note held
    refine ⟨placed, at_, ?_⟩
    rcases which with rfl | ⟨_, none_, ticket, rfl, _⟩
    · exact ⟨rfl, rfl, rfl, fun _ is => is⟩
    · exact ⟨rfl, rfl, rfl, fun t is => by rw [none_] at is; cases is⟩
  · obtain ⟨note, source⟩ := place_source cfg s key held
    obtain ⟨placed', at_, which⟩ := each i note source
    have same : placed' = placed := by
      have : (s.place cfg key).notes[i]? = some placed' := at_
      rw [held] at this
      exact (Option.some.inj this).symm
    subst same
    rcases which with rfl | ⟨its, _, ticket, rfl, named⟩
    · obtain ⟨l, at'⟩ := sent i placed' n source numbered
      exact ⟨l, Notices.notice_prefix (logs _) at'⟩
    · simp only [Option.some.injEq] at numbered
      obtain ⟨l, at'⟩ := named n numbered
      refine ⟨l, ?_⟩
      show (Notices.notices ((s.place cfg key).noticesOf cfg note.key))[n]? = _
      rw [place_noticesOf_eq ended, ite_eq_left its.symm, its]
      exact at'

/-- The run decides in memory the notices it holds for `key`, against a log whose current life ended,
and changes no notices log. -/
theorem NotesStep.decided {cfg : PipelineConfig} {s t : PipelineState} (key : Key) (life : Option Nat)
    (maxNotices maxLength : Option Nat) (notices : t.notices = s.notices) (ended : Notices.closed (s.noticesOf cfg key) = true)
    (notes : t.notes = decideAll life key maxNotices maxLength (s.noticesOf cfg key) s.notes) : NotesStep cfg s t := by
  have logs : ∀ k, t.noticesOf cfg k = s.noticesOf cfg k := fun k => by unfold noticesOf noticesLog; rw [notices]
  have each := (decideAll_each life key maxNotices maxLength (s.noticesOf cfg key) ended s.notes).2
  refine ⟨⟨fun k => by rw [logs]; exact List.prefix_refl _, fun i note held => ?_⟩, fun sent i placed n held numbered => ?_⟩
  · obtain ⟨placed, at_, which⟩ := each i note held
    refine ⟨placed, by rw [notes]; exact at_, ?_⟩
    rcases which with rfl | ⟨_, none_, _, rfl, _⟩
    · exact ⟨rfl, rfl, rfl, fun _ is => is⟩
    · exact ⟨rfl, rfl, rfl, fun t is => by rw [none_] at is; cases is⟩
  · rw [notes] at held
    have length := (decideAll_each life key maxNotices maxLength (s.noticesOf cfg key) ended s.notes).1
    have below : i < s.notes.length := by have := (List.getElem?_eq_some_iff.mp held).1; omega
    obtain ⟨placed', at_, which⟩ := each i _ (List.getElem?_eq_getElem below)
    rw [held] at at_
    cases at_
    rcases which with same | ⟨its, _, _, shape, _, named⟩
    · obtain ⟨l, at'⟩ := sent i _ n (List.getElem?_eq_getElem below) (by rw [← same]; exact numbered)
      exact ⟨l, by rw [logs, same]; exact at'⟩
    · rw [shape] at numbered ⊢
      simp only [Option.some.injEq] at numbered
      obtain ⟨l, at'⟩ := named n numbered
      exact ⟨l, by rw [logs, its]; exact at'⟩

theorem NotesStep.place {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (key : Key) {fails : Bool} :
    NotesStep cfg s (s.place cfg key fails) := by
  cases fails
  · exact NotesStep.placeWritten ended key
  · by_cases closed : Notices.closed (s.noticesOf cfg key) = true
    · exact NotesStep.decided key _ _ _ rfl closed (by rw [place_failed_notes, ite_eq_left closed])
    · exact NotesStep.same rfl (by rw [place_failed_notes, ite_eq_right closed])

/-! ## Each step of a run keeps what it decided -/

theorem NotesStep.handle {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (ended : s.LogsEnded)
    (event : QueueEvent) : NotesStep cfg s (handle cfg env s event) := by
  cases event with
  | queued task => exact NotesStep.withNotices ended _ _ Notices.reopen_grows
  | start task attempt running slots =>
    simp only [PipelineState.handle]
    split
    · split
      · exact (NotesStep.same rfl rfl).trans (NotesStep.place (s := s.withEmitted cfg task.key
          (Emitted.begin task.fingerprint (Notices.life (s.noticesOf cfg task.key)))) (ended.withEmitted cfg _ _) _)
      · exact NotesStep.place ended _
    · split
      · exact (NotesStep.same rfl rfl).trans
          (NotesStep.place (s := (s.beginLife cfg task).mark
            task.key (journalRows cfg.format s.journal).length) (((ended.withEmitted cfg _ _).same rfl rfl).same rfl rfl) _)
      · exact (NotesStep.same rfl rfl).trans
          (NotesStep.place (s := s.mark task.key (journalRows cfg.format s.journal).length) (ended.same rfl rfl) _)
  | result r a => exact NotesStep.same rfl rfl
  | ended result attempt =>
    exact ((NotesStep.same (t := s.finishLife cfg result.task.key) rfl rfl).trans
      (NotesStep.withNotices (ended.finishLife cfg _) _ _ Notices.close_grows)).trans
      ((NotesStep.same rfl rfl).trans (NotesStep.place (s := ((s.finishLife cfg result.task.key).withNotices cfg
        result.task.key Notices.close).unmarkEnded result.task.key)
        (((ended.finishLife cfg _).withNotices cfg _ _).same rfl rfl) _))
  | deferred task cause =>
    exact ((NotesStep.same (t := s.finishLife cfg task.key) rfl rfl).trans
      (NotesStep.withNotices (ended.finishLife cfg _) _ _ Notices.close_grows)).trans
      ((NotesStep.same rfl rfl).trans (NotesStep.place (s := ((s.finishLife cfg task.key).withNotices cfg
        task.key Notices.close).unmarkDeferred task.key)
        (((ended.finishLife cfg _).withNotices cfg _ _).same rfl rfl) _))
  | finished result => exact NotesStep.same rfl rfl
  | asked task number =>
    show NotesStep cfg s (s.wakeAnswered cfg task.key number)
    rw [wakeAnswered_shape]
    exact NotesStep.same rfl rfl
  | continued => exact NotesStep.refl cfg s
  | duplicateKeyRefused => exact NotesStep.refl cfg s
  | retry => exact NotesStep.refl cfg s
  | throttle => exact NotesStep.refl cfg s

theorem NotesStep.handleAll {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState), s.LogsEnded →
      NotesStep cfg s (events.foldl (PipelineState.handle cfg env) s) := by
  intro events
  induction events with
  | nil => intro s _; exact NotesStep.refl cfg s
  | cons event rest ih =>
    intro s ended
    exact (NotesStep.handle env ended event).trans (ih _ (ended.handle cfg env event))

theorem NotesStep.withQueue {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (ended : s.LogsEnded)
    (q : QueueState) : NotesStep cfg s (s.withQueue cfg env q) :=
  (NotesStep.same (t := { s with queue := q }) rfl rfl).trans (NotesStep.handleAll env _ _ (ended.same rfl rfl))

theorem NotesStep.tellCancel {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (ended : s.LogsEnded)
    (key : Key) : NotesStep cfg s (s.tellCancel cfg env key) := by
  unfold PipelineState.tellCancel
  dsimp only
  split
  · exact (NotesStep.withQueue env ended _).trans
      (NotesStep.withNotices (ended.withQueue cfg env _) _ _ Notices.close_grows)
  · exact NotesStep.withQueue env ended _

theorem NotesStep.cancelTask {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (ended : s.LogsEnded)
    (key : Key) (reason : String) : NotesStep cfg s (s.cancelTask cfg env key reason cause).1 :=
  cancelTask_induct (NotesStep cfg s ·) (NotesStep.refl cfg s) fun c =>
    (NotesStep.same (s := s) (t := { s with cancels := c }) rfl rfl).trans
      (NotesStep.tellCancel (s := { s with cancels := c }) env (ended.same rfl rfl) key)

theorem NotesStep.cancelOne {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (ended : s.LogsEnded)
    (key : Key) : NotesStep cfg s (s.cancelOne cfg env key) :=
  NotesStep.cancelTask env ended key unawaitedReason

theorem NotesStep.cancelEach {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), s.LogsEnded →
      NotesStep cfg s (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s _; exact NotesStep.refl cfg s
  | cons key rest ih =>
    intro s ended
    exact (NotesStep.cancelOne env ended key).trans (ih _ (ended.cancelOne cfg env key))

theorem NotesStep.drive {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (ended : s.LogsEnded)
    (driver : FlowDriverState) (made : List Task) : NotesStep cfg s (s.drive cfg env driver made) := by
  unfold PipelineState.drive
  dsimp only
  have moved : (s.withDriver cfg env driver : PipelineState).LogsEnded := ended.same rfl rfl
  exact (NotesStep.same (t := s.withDriver cfg env driver) rfl rfl).trans
    ((NotesStep.withQueue env moved _).trans (NotesStep.cancelEach env _ _ (moved.withQueue cfg env _)))

theorem NotesStep.taskCall {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (ended : s.LogsEnded)
    (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) :
    NotesStep cfg s (s.taskCall cfg env call decl unit asked after params) := by
  unfold PipelineState.taskCall
  split
  · exact NotesStep.same rfl rfl
  · rename_i node _
    exact (NotesStep.same (t := { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made }) rfl rfl).trans
      (NotesStep.drive (s := { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made }) env (ended.same rfl rfl)
        (s.driver.add call node.key env.task.cancelUnawaited) [env.task])

/-- Every change of the notices appends to the log: the rows of a log before are the first rows
of the log after. -/
theorem prefixKeep (cfg : PipelineConfig) (s : PipelineState) :
    NoticesKeep (fun key L => s.noticesOf cfg key <+: L) :=
  ⟨fun _ _ _ _ _ log held => held.trans (Notices.send_grows _ _ _ _ log),
    fun _ _ _ log held => held.trans (Notices.take_grows _ _ log),
    fun _ log held => held.trans (Notices.close_grows log),
    fun _ log held => held.trans (Notices.reopen_grows log),
    fun _ _ _ _ _ log held => held.trans (Notices.sendAnswer_grows _ _ _ _ log),
    fun _ _ _ _ log held => held.trans (Notices.handAnswer_grows _ _ _ log),
    fun _ _ _ _ _ _ log _ held => held.trans (Notices.notify_grows _ _ _ _ _ log)⟩

theorem NotesStep.pollAsk {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (key : Key)
    (written : Bool) : NotesStep cfg s (s.pollAsk cfg key written) :=
  NotesStep.grows (by rw [(pollAsk_step cfg s key written).shape])
    (Holds.pollAsk (Q := fun key L => s.noticesOf cfg key <+: L) (fun _ => List.prefix_refl _) ended
      (prefixKeep cfg s) key written)

theorem NotesStep.answer {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (key : Key)
    (number : Nat) (text : String) : NotesStep cfg s (s.answer cfg key number text) :=
  NotesStep.grows (by rw [(answer_step cfg s key number text).shape])
    (Holds.answer (Q := fun key L => s.noticesOf cfg key <+: L) (fun _ => List.prefix_refl _) ended
      (prefixKeep cfg s) key number text)

theorem NotesStep.closeAsked {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (env : PipelineEnv)
    (ready : Bool) (now : Time) (lost : List Key) : NotesStep cfg s (s.closeAsked cfg env ready now lost) :=
  NotesStep.grows (by rw [(closeAsked_step cfg s env ready now lost).shape])
    (Holds.closeAsked (Q := fun key L => s.noticesOf cfg key <+: L) (fun _ => List.prefix_refl _) ended
      (prefixKeep cfg s) env ready now lost)

theorem NotesStep.notify {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (key : Key)
    (id : NoticeId) (text : String) : NotesStep cfg s (s.notify cfg key id text) := by
  cases holding : s.holds key with
  | true =>
    rw [notify_held cfg s key id text holding]
    exact NotesStep.append ⟨key, id, text, none⟩ rfl (fun _ => List.prefix_refl _) (fun n is => by cases is)
  | false =>
    refine NotesStep.append _ (notify_notes cfg s key id text holding) (fun other => ?_) (fun n is => ?_)
    · rw [notify_noticesOf ended key other id text holding]
      split
      · rename_i same
        subst same
        exact Notices.notify_grows _ _ _ _ _ _
      · exact List.prefix_refl _
    · simp only [Option.some.injEq] at is
      obtain ⟨l, sent⟩ := Notices.notify_ticket_flow is
      refine ⟨l, ?_⟩
      show (Notices.notices ((s.notify cfg key id text).noticesOf cfg key))[n]? = _
      rw [notify_noticesOf ended key key id text holding, ite_eq_left rfl]
      exact sent

theorem NotesStep.poll {cfg : PipelineConfig} (s : PipelineState) (key : Key) : NotesStep cfg s (s.poll cfg key) := by
  unfold PipelineState.poll
  split
  · exact NotesStep.refl cfg s
  · split
    · exact NotesStep.same rfl rfl
    · exact NotesStep.refl cfg s

theorem NotesStep.withEmitted {cfg : PipelineConfig} (s : PipelineState) (key : Key)
    (change : List EmittedRow → List EmittedRow) : NotesStep cfg s (s.withEmitted cfg key change) :=
  NotesStep.same rfl rfl

theorem NotesStep.reserve {cfg : PipelineConfig} (s : PipelineState) (key : Key) (need : Option Cost) :
    NotesStep cfg s (s.reserve cfg key need) :=
  NotesStep.same rfl rfl

theorem NotesStep.settle {cfg : PipelineConfig} (s : PipelineState) (key : Key) (cost : Option Cost) :
    NotesStep cfg s (s.settle cfg key cost) :=
  NotesStep.same rfl rfl

/-- In every state a run reaches, each ticket with a number that the run keeps for flow code names
a notice of flow code that answers no question in its key's notices log. -/
theorem Reachable.ticketsSent {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) : TicketsSent cfg s := by
  induction h with
  | start => intro i note n held; simp [initial] at held
  | called env call decl unit asked after params _ reached _ _ ih =>
    exact (NotesStep.taskCall env reached.logsEnded call decl unit asked after params).2 ih
  | refused env call decl unit asked after params _ reached _ ih =>
    exact (NotesStep.taskCall env reached.logsEnded call decl unit asked after params).2 ih
  | createTop env reached ih => exact (NotesStep.drive env reached.logsEnded _ _).2 ih
  | create env _ reached _ ih => exact (NotesStep.drive env reached.logsEnded _ _).2 ih
  | wait env _ _ reached _ ih => exact (NotesStep.drive env reached.logsEnded _ _).2 ih
  | give env reached ih => exact (NotesStep.drive env reached.logsEnded _ _).2 ih
  | cancelled env _ reached ih => exact (NotesStep.drive env reached.logsEnded _ _).2 ih
  | ended env _ _ reached ih => exact (NotesStep.drive env reached.logsEnded _ _).2 ih
  | closeStuck env _ reached ih => exact (NotesStep.drive env reached.logsEnded _ _).2 ih
  | endStuck env _ reached ih => exact (NotesStep.drive env reached.logsEnded _ _).2 ih
  | cancelRest env reached ih => exact (NotesStep.drive env reached.logsEnded _ _).2 ih
  | closeRest env reached ih => exact (NotesStep.drive env reached.logsEnded _ _).2 ih
  | read env _ _ reached _ ih => exact (NotesStep.drive env reached.logsEnded _ _).2 ih
  | nextItem env _ _ reached ih => exact (NotesStep.drive env reached.logsEnded _ _).2 ih
  | arrivals env _ _ reached _ ih => exact (NotesStep.drive env reached.logsEnded _ _).2 ih
  | addSource env _ _ reached _ ih => exact (NotesStep.drive env reached.logsEnded _ _).2 ih
  | nextArrival env _ _ reached ih => exact (NotesStep.drive env reached.logsEnded _ _).2 ih
  | closeArrivals env _ reached ih => exact (NotesStep.drive env reached.logsEnded _ _).2 ih
  | started env _ reached _ ih => exact (NotesStep.drive env reached.logsEnded _ _).2 ih
  | pass env reached ih => exact (NotesStep.withQueue env reached.logsEnded _).2 ih
  | done env _ _ _ reached _ _ _ _ _ _ ih => exact (NotesStep.withQueue env reached.logsEnded _).2 ih
  | giveUp env reached ih => exact (NotesStep.withQueue env reached.logsEnded _).2 ih
  | take key session point reached _ _ ih =>
    exact (NotesStep.withNotices reached.logsEnded key _ (Notices.take_grows session point)).2 ih
  | ask key session reached _ _ ih =>
    exact (NotesStep.withNotices reached.logsEnded key _ (Notices.ask_grows session)).2 ih
  | emit key attempt session _ _ _ ih => exact (NotesStep.withEmitted _ key _).2 ih
  | poll key _ _ _ ih => exact (NotesStep.poll _ key).2 ih
  | reserve key need _ _ ih => exact (NotesStep.reserve _ key need).2 ih
  | stop _ ih => exact (NotesStep.same rfl rfl).2 ih
  | settle key cost _ _ ih => exact (NotesStep.settle _ key cost).2 ih
  | personNotice key text reached ih =>
    exact (NotesStep.withNotices reached.logsEnded key _ (Notices.send_grows _ _ _ _)).2 ih
  | notify key id text reached ih => exact (NotesStep.notify reached.logsEnded key id text).2 ih
  | question key attempt session same _ _ _ ih => exact (NotesStep.withEmitted _ key _).2 ih
  | pollAsk key written reached _ _ ih => exact (NotesStep.pollAsk reached.logsEnded key written).2 ih
  | handAnswer key session life number reached _ _ ih =>
    exact (NotesStep.withNotices reached.logsEnded key _ (Notices.handAnswer_grows session life number)).2 ih
  | answer key number text reached ih => exact (NotesStep.answer reached.logsEnded key number text).2 ih
  | closeAsked env ready now lost reached ih => exact (NotesStep.closeAsked reached.logsEnded env ready now lost).2 ih
  | awaitOutcome env _ _ _ reached _ _ ih => exact (NotesStep.drive env reached.logsEnded _ _).2 ih
  | @deadline _ _ s env call seconds inside reached ih =>
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact (NotesStep.drive env reached.logsEnded _ _).2 ih
  | clock env reached ih => exact (NotesStep.drive env reached.logsEnded _ _).2 ih
  | attach env reached ih => exact (NotesStep.drive env reached.logsEnded _ _).2 ih
  | dueRecorded env reached ih => exact (NotesStep.drive env reached.logsEnded _ _).2 ih
  | readNotices _ _ ih => exact ih
  | cancelTask env key reason reached _ ih => exact (NotesStep.cancelTask env reached.logsEnded key reason).2 ih
  | resume _ _ _ _ _ => intro i note n held; simp [PipelineState.resume] at held

/-! ## Final: what flow code read stays -/

/-- What the log decided of the `i`-th notice, from the notice the run keeps there. -/
theorem outcomeOf_of {s : PipelineState} {cfg : PipelineConfig} {i : Nat} {note : FlowNotice}
    (held : s.notes[i]? = some note) :
    s.outcomeOf cfg i = note.ticket.bind (Notices.outcome (s.noticesOf cfg note.key)) := by
  unfold outcomeOf
  rw [held]

/-- Each step of a run within an invocation keeps what the state it was made of decided: a task
call, a call of the driver, a call of the queue, a change of a notices log by a function of the
notices that appends to it, a change of an emitted rows log, a poll of rows or of a question, an
answer of flow code, the close of the asked questions, a reservation, a settle, and a notice of flow
code. -/
theorem Reachable.steps_kept {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) :
    (∀ (env : PipelineEnv) (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key)
        (after : List Key) (params : String), NotesKept cfg s (s.taskCall cfg env call decl unit asked after params))
      ∧ (∀ (env : PipelineEnv) (driver : FlowDriverState) (made : List Task), NotesKept cfg s (s.drive cfg env driver made))
      ∧ (∀ (env : PipelineEnv) (q : QueueState), NotesKept cfg s (s.withQueue cfg env q))
      ∧ (∀ (key : Key) (change : List NoticeRow → List NoticeRow), (∀ log, log <+: change log) →
          NotesKept cfg s (s.withNotices cfg key change))
      ∧ (∀ (key : Key) (change : List EmittedRow → List EmittedRow), NotesKept cfg s (s.withEmitted cfg key change))
      ∧ (∀ key : Key, NotesKept cfg s (s.poll cfg key))
      ∧ (∀ (key : Key) (written : Bool), NotesKept cfg s (s.pollAsk cfg key written))
      ∧ (∀ (key : Key) (number : Nat) (text : String), NotesKept cfg s (s.answer cfg key number text))
      ∧ (∀ (env : PipelineEnv) (ready : Bool) (now : Time) (lost : List Key),
          NotesKept cfg s (s.closeAsked cfg env ready now lost))
      ∧ (∀ (key : Key) (need : Option Cost), NotesKept cfg s (s.reserve cfg key need))
      ∧ (∀ (key : Key) (cost : Option Cost), NotesKept cfg s (s.settle cfg key cost))
      ∧ ∀ (key : Key) (id : NoticeId) (text : String), NotesKept cfg s (s.notify cfg key id text) :=
  ⟨fun env call decl unit asked after params => (NotesStep.taskCall env h.logsEnded call decl unit asked after params).1,
    fun env driver made => (NotesStep.drive env h.logsEnded driver made).1,
    fun env q => (NotesStep.withQueue env h.logsEnded q).1,
    fun key change grows => (NotesStep.withNotices h.logsEnded key change grows).1,
    fun key change => (NotesStep.withEmitted s key change).1,
    fun key => (NotesStep.poll s key).1,
    fun key written => (NotesStep.pollAsk h.logsEnded key written).1,
    fun key number text => (NotesStep.answer h.logsEnded key number text).1,
    fun env ready now lost => (NotesStep.closeAsked h.logsEnded env ready now lost).1,
    fun key need => (NotesStep.reserve s key need).1,
    fun key cost => (NotesStep.settle s key cost).1,
    fun key id text => (NotesStep.notify h.logsEnded key id text).1⟩

/-- Final: once flow code reads an outcome of its `i`-th notice in a state a run reaches, it reads
the same in every state the run reaches that keeps what that state decided (`NotesKept`), as every
step of the invocation does (`Reachable.steps_kept`). -/
theorem Reachable.outcome_kept {cfg : PipelineConfig} {began began' : PipelineState} {ids ids' : List Task}
    {s t : PipelineState} (hs : Reachable cfg began ids s) (ht : Reachable cfg began' ids' t) (kept : NotesKept cfg s t)
    {i : Nat} {o : NoticeOutcome} (decided : s.outcomeOf cfg i = some o) : t.outcomeOf cfg i = some o := by
  cases held : s.notes[i]? with
  | none => unfold outcomeOf at decided; rw [held] at decided; cases decided
  | some note =>
    rw [outcomeOf_of held] at decided
    cases ticket : note.ticket with
    | none => rw [ticket] at decided; cases decided
    | some tk =>
      rw [ticket] at decided
      obtain ⟨now, at_, key, _, _, same⟩ := kept.2 i note held
      rw [outcomeOf_of at_, same tk ticket, key]
      refine (ht.components.notices note.key).outcome_final (kept.1 note.key) (fun n is => ?_) decided
      obtain ⟨l, sent⟩ := hs.ticketsSent i note n held (by rw [ticket, is])
      exact ⟨l, none, sent⟩

/-- A resume ends the invocation and drops its notices (`notes`), but keeps each key's notices log
as the first rows of the log it begins with: the outcomes a log decided stay across it
(`Notices.Reachable.outcome_final`). -/
theorem Reachable.resume_logs {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (env : PipelineEnv) (appending : Option TaskResult) {taken : Bool} (cut : s.CutWrites cfg env appending)
    (key : Key) : s.noticesOf cfg key <+: (s.resume cfg env appending taken).noticesOf cfg key
      ∧ (s.resume cfg env appending taken).notes = [] := by
  refine ⟨?_, rfl⟩
  rcases resume_noticesOf cfg env appending s key (h.logsEnded.1 key) cut.1 with is | ⟨_, empty, _⟩
  · rw [is]
    exact (List.prefix_append _ _).trans (Notices.close_grows _)
  · rw [empty]
    exact List.nil_prefix

/-! ## Truthful: the outcome says what the log holds -/

/-- Truthful: of a notice of flow code whose ticket has the number `n`, the ticket names a notice of
flow code in its key's log, sent in a life `l`; flow code reads `handed` exactly when a `handed` row
of life `l` in the log names `n`, and `untaken` exactly when no row hands `n` and life `l` ended. -/
theorem Reachable.outcome_truthful {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) {i : Nat} {note : FlowNotice} {n : Nat}
    (held : s.notes[i]? = some note) (numbered : note.ticket = some (.ok n)) :
    ∃ l, (Notices.notices (s.noticesOf cfg note.key))[n]? = some ⟨.flow, l, none⟩
      ∧ (s.outcomeOf cfg i = some .handed ↔ ∃ before session point numbers after,
          s.noticesOf cfg note.key = before ++ .handed session point numbers :: after ∧ n ∈ numbers
            ∧ Notices.life before = l)
      ∧ (s.outcomeOf cfg i = some .untaken ↔ (∀ row ∈ s.noticesOf cfg note.key, Notices.handsNotice n row = false)
          ∧ (l < Notices.life (s.noticesOf cfg note.key)
            ∨ (l = Notices.life (s.noticesOf cfg note.key) ∧ Notices.closed (s.noticesOf cfg note.key) = true))) := by
  obtain ⟨l, sent⟩ := h.ticketsSent i note n held numbered
  rw [outcomeOf_of held, numbered]
  exact ⟨l, sent, (h.components.notices note.key).outcome_handed sent, Notices.outcome_untaken sent⟩

theorem outcome_ok_ne_refused (log : List NoticeRow) (n : Nat) (reason : NoticeRefusal) :
    Notices.outcome log (.ok n) ≠ some (.refused reason) := by
  simp only [Notices.outcome]
  split
  · simp
  · split
    · split <;> simp
    · simp

/-- Flow code reads a refusal exactly of a notice whose ticket is that refusal, which numbers no
notice, so no row hands it. -/
theorem outcomeOf_refused (s : PipelineState) (cfg : PipelineConfig) (i : Nat) (reason : NoticeRefusal) :
    s.outcomeOf cfg i = some (.refused reason) ↔ ∃ note, s.notes[i]? = some note ∧ note.ticket = some (.error reason) := by
  constructor
  · intro is
    cases held : s.notes[i]? with
    | none => unfold outcomeOf at is; rw [held] at is; cases is
    | some note =>
      rw [outcomeOf_of held] at is
      refine ⟨note, rfl, ?_⟩
      cases ticket : note.ticket with
      | none => rw [ticket] at is; cases is
      | some t =>
        rw [ticket] at is
        cases t with
        | error r =>
          simp only [Option.bind_some, Notices.outcome, Option.some.injEq, NoticeOutcome.refused.injEq] at is
          rw [is]
        | ok n => exact absurd is (outcome_ok_ne_refused _ n reason)
  · rintro ⟨note, held, ticket⟩
    rw [outcomeOf_of held, ticket]
    rfl

/-- An `untaken` notice is one whose ticket has a number that no row of its key's log hands. -/
theorem Reachable.untaken_unhanded {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) {i : Nat} (untaken : s.outcomeOf cfg i = some .untaken) :
    ∃ note n, s.notes[i]? = some note ∧ note.ticket = some (.ok n)
      ∧ ∀ row ∈ s.noticesOf cfg note.key, Notices.handsNotice n row = false := by
  cases held : s.notes[i]? with
  | none => unfold outcomeOf at untaken; rw [held] at untaken; cases untaken
  | some note =>
    have read := untaken
    rw [outcomeOf_of held] at read
    cases ticket : note.ticket with
    | none => rw [ticket] at read; cases read
    | some t =>
      cases t with
      | error r => rw [ticket] at read; cases read
      | ok n =>
        obtain ⟨_, _, _, unhanded⟩ := h.outcome_truthful held ticket
        exact ⟨note, n, rfl, ticket, (unhanded.mp untaken).1⟩

/-! ## The notices the run holds -/

/-- Each notice of `notes` with no ticket is of a key whose end or deferral the queue's log does not
tell of. -/
def Unplaced (s : PipelineState) : Prop :=
  ∀ (i : Nat) (note : FlowNotice), s.notes[i]? = some note → note.ticket = none → s.endedKey note.key = false

/-- A notice of `notes` with no ticket, of a key whose end the queue's log does not tell of, is of a
key the run holds. -/
theorem holds_of_unticketed {s : PipelineState} {i : Nat} {note : FlowNotice} (held : s.notes[i]? = some note)
    (none_ : note.ticket = none) (open_ : s.endedKey note.key = false) : s.holds note.key = true := by
  have any : (s.notes.any fun n => n.key == note.key && n.ticket.isNone) = true :=
    List.any_eq_true.mpr ⟨note, List.mem_of_getElem? held, by simp [none_]⟩
  simp [PipelineState.holds, open_, any]

theorem Unplaced.same {s t : PipelineState} (h : Unplaced s) (notes : t.notes = s.notes)
    (log : t.queue.log = s.queue.log) : Unplaced t := by
  intro i note held none_
  rw [notes] at held
  have was := h i note held none_
  unfold PipelineState.endedKey at was ⊢
  rw [log]
  exact was

/-- A notice that has no ticket after the run wrote the notices it holds for `key` had none
before, at the same place, and is of another key. -/
theorem placed_unticketed (cfg : PipelineConfig) (s : PipelineState) (key : Key) {i : Nat} {note : FlowNotice}
    (held : (s.place cfg key).notes[i]? = some note) (none_ : note.ticket = none) :
    s.notes[i]? = some note ∧ note.key ≠ key := by
  have unique : ∀ x, (placeAll (s.noticeLife cfg key) key (cfg.maxNotices key) (cfg.maxLength key)
      (s.noticesOf cfg key) s.notes).2[i]? = some x → x = note := by
    intro x is
    have : (s.place cfg key).notes[i]? = some x := is
    rw [held] at this
    exact (Option.some.inj this).symm
  obtain ⟨source, at_src⟩ := place_source cfg s key held
  obtain ⟨placed, at_, which⟩ := (placeAll_each (s.noticeLife cfg key) key (cfg.maxNotices key) (cfg.maxLength key)
    s.notes (s.noticesOf cfg key)).2 i source at_src
  have is := unique placed at_
  rcases which with same | ⟨_, _, ticket, shape, _⟩
  · have src : source = note := same.symm.trans is
    subst src
    refine ⟨at_src, fun its => ?_⟩
    obtain ⟨placed', at', _, _, _, _, isSome⟩ := (placeAll_notes (s.noticeLife cfg key) key (cfg.maxNotices key)
      (cfg.maxLength key) s.notes (s.noticesOf cfg key)).2 i source at_src
    have some_ := isSome its
    rw [unique placed' at', none_] at some_
    cases some_
  · rw [← is, shape] at none_
    simp at none_

/-- A notice that has no ticket after the run placed the notices it holds for `key` had none before,
at the same place; and it is of another key, when the append did not fail or the key's log is
closed, for then the run wrote or decided every notice it held for the key. -/
theorem place_unticketed (cfg : PipelineConfig) (s : PipelineState) (key : Key) {fails : Bool} {i : Nat}
    {note : FlowNotice} (held : (s.place cfg key fails).notes[i]? = some note) (none_ : note.ticket = none) :
    s.notes[i]? = some note ∧ (fails = false ∨ Notices.closed (s.noticesOf cfg key) = true → note.key ≠ key) := by
  cases fails
  · exact (placed_unticketed cfg s key held none_).imp_right fun differ _ => differ
  · by_cases closed : Notices.closed (s.noticesOf cfg key) = true
    · rw [place_failed_decides cfg s key closed] at held
      exact (placed_unticketed cfg s key held none_).imp_right fun differ _ => differ
    · rw [place_failed_notes, ite_eq_right closed] at held
      exact ⟨held, fun c => by rcases c with c | c <;> simp_all⟩

/-- The run's handling of an event of the queue keeps `notes`, or it is the run's `place` of a key in
a state with the notices of `s`. -/
theorem handle_shape (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (event : QueueEvent) :
    (handle cfg env s event).notes = s.notes
      ∨ ∃ (y : PipelineState) (key : Key) (fails : Bool), y.notes = s.notes ∧ handle cfg env s event = y.place cfg key fails := by
  cases event with
  | start task attempt running slots =>
    right
    simp only [PipelineState.handle]
    split
    · split
      · refine ⟨_, _, _, ?_, rfl⟩; rfl
      · refine ⟨_, _, _, ?_, rfl⟩; rfl
    · split
      · refine ⟨_, _, _, ?_, rfl⟩; rfl
      · refine ⟨_, _, _, ?_, rfl⟩; rfl
  | ended r a =>
    exact .inr ⟨((s.finishLife cfg r.task.key).withNotices cfg r.task.key Notices.close).unmarkEnded r.task.key,
      r.task.key, _, rfl, rfl⟩
  | deferred task c =>
    exact .inr ⟨((s.finishLife cfg task.key).withNotices cfg task.key Notices.close).unmarkDeferred task.key,
      task.key, _, rfl, rfl⟩
  | asked task number =>
    left
    show (s.wakeAnswered cfg task.key number).notes = s.notes
    rw [wakeAnswered_shape]
  | queued => exact .inl rfl
  | result => exact .inl rfl
  | finished => exact .inl rfl
  | continued => exact .inl rfl
  | duplicateKeyRefused => exact .inl rfl
  | retry => exact .inl rfl
  | throttle => exact .inl rfl

/-- The notices log of `key` after the end of its current life is closed. -/
theorem closed_after_close {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (key : Key) :
    Notices.closed (((s.finishLife cfg key).withNotices cfg key Notices.close).noticesOf cfg key) = true := by
  rw [withNotices_noticesOf (ended.finishLife cfg _) _ _ _ Notices.close_grows, ite_eq_left rfl]
  exact Notices.closed_close _

/-- What the run's handling of one event of the queue does to a notice that has no ticket after
it: the notice was at its place, with no ticket, and the event is no end and no deferral of a task of
its key, each of which writes or decides the notices the run holds for the key. -/
theorem handle_unticketed (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (ended : s.LogsEnded)
    (event : QueueEvent) {i : Nat} {note : FlowNotice} (held : (handle cfg env s event).notes[i]? = some note)
    (none_ : note.ticket = none) :
    s.notes[i]? = some note
      ∧ (∀ r a, event = .ended r a → r.task.key ≠ note.key)
      ∧ (∀ task c, event = .deferred task c → task.key ≠ note.key) := by
  cases event with
  | ended result attempt =>
    have held' : ((((s.finishLife cfg result.task.key).withNotices cfg result.task.key Notices.close).unmarkEnded
        result.task.key).place cfg result.task.key (env.placeFails result.task.key)).notes[i]? = some note := held
    obtain ⟨src, differ⟩ := place_unticketed cfg _ result.task.key held' none_
    exact ⟨src, (fun r a is its => by cases is; exact differ (.inr (closed_after_close ended _)) its.symm),
      (fun _ _ is => nomatch is)⟩
  | deferred task cause =>
    have held' : ((((s.finishLife cfg task.key).withNotices cfg task.key Notices.close).unmarkDeferred
        task.key).place cfg task.key (env.placeFails task.key)).notes[i]? = some note := held
    obtain ⟨src, differ⟩ := place_unticketed cfg _ task.key held' none_
    exact ⟨src, (fun _ _ is => nomatch is), (fun t c is its => by cases is; exact differ (.inr (closed_after_close ended _)) its.symm)⟩
  | _ =>
    rcases handle_shape cfg env s _ with same | ⟨y, key, fails, notes, is⟩
    · rw [same] at held
      exact ⟨held, (fun _ _ is => nomatch is), (fun _ _ is => nomatch is)⟩
    · rw [is] at held
      obtain ⟨src, _⟩ := place_unticketed cfg y key held none_
      rw [notes] at src
      exact ⟨src, (fun _ _ is => nomatch is), (fun _ _ is => nomatch is)⟩

theorem handleAll_unticketed (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState), s.LogsEnded → ∀ {i : Nat} {note : FlowNotice},
      (events.foldl (PipelineState.handle cfg env) s).notes[i]? = some note → note.ticket = none →
      s.notes[i]? = some note
        ∧ ∀ e ∈ events, (∀ r a, e = .ended r a → r.task.key ≠ note.key)
          ∧ (∀ task c, e = .deferred task c → task.key ≠ note.key) := by
  intro events
  induction events with
  | nil => intro s _ i note held _; exact ⟨held, fun _ mem => nomatch mem⟩
  | cons event rest ih =>
    intro s ended i note held none_
    obtain ⟨mid, quiet⟩ := ih (handle cfg env s event) (ended.handle cfg env event) held none_
    obtain ⟨src, endedNot, deferredNot⟩ := handle_unticketed cfg env s ended event mid none_
    refine ⟨src, fun e mem => ?_⟩
    rcases List.mem_cons.mp mem with rfl | later
    · exact ⟨endedNot, deferredNot⟩
    · exact quiet e later

theorem Unplaced.withQueue {s : PipelineState} (h : Unplaced s) (ended : s.LogsEnded) (cfg : PipelineConfig)
    (env : PipelineEnv) {q : QueueState} (grew : s.queue.log <:+ q.log) : Unplaced (s.withQueue cfg env q) := by
  intro i note held none_
  obtain ⟨source, quiet⟩ := handleAll_unticketed cfg env (addedEvents s.queue q) { s with queue := q }
    (ended.same rfl rfl) held none_
  have notEnded := h i note source none_
  have split := addedEvents_suffix grew
  cases e : (s.withQueue cfg env q).endedKey note.key with
  | false => rfl
  | true =>
    exfalso
    rw [endedKey_iff, withQueue_log, split] at e
    rcases e with ⟨r, a, mem, its⟩ | ⟨task, c, mem, its⟩
    · rcases List.mem_append.mp mem with new | old
      · exact (quiet _ (List.mem_reverse.mp new)).1 r a rfl its
      · rw [(endedKey_iff s _).mpr (.inl ⟨r, a, old, its⟩)] at notEnded
        cases notEnded
    · rcases List.mem_append.mp mem with new | old
      · exact (quiet _ (List.mem_reverse.mp new)).2 task c rfl its
      · rw [(endedKey_iff s _).mpr (.inr ⟨task, c, old, its⟩)] at notEnded
        cases notEnded

theorem cancel_grew (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) :
    s.queue.log <:+ (cancel (s.queueEnv cfg env) s.queue key).1.log := by
  cases found : s.queue.queued.find? (·.task.key == key) with
  | some e => exact (QueueState.cancel_queued _ s.queue key found).1.log
  | none =>
    cases runs : s.queue.running.any (·.task.key == key) with
    | true => rw [QueueState.cancel_running _ s.queue key found runs]; exact List.suffix_refl _
    | false => rw [QueueState.cancel_idle _ s.queue key found runs]; exact List.suffix_refl _

theorem Unplaced.tellCancel {s : PipelineState} (h : Unplaced s) (ended : s.LogsEnded) (cfg : PipelineConfig)
    (env : PipelineEnv) (key : Key) : Unplaced (s.tellCancel cfg env key) := by
  unfold PipelineState.tellCancel
  dsimp only
  have queued := h.withQueue ended cfg env (cancel_grew cfg env s key)
  split
  · exact queued.same rfl rfl
  · exact queued

theorem Unplaced.cancelTask {s : PipelineState} (h : Unplaced s) (ended : s.LogsEnded) (cfg : PipelineConfig)
    (env : PipelineEnv) (key : Key) (reason : String) : Unplaced (s.cancelTask cfg env key reason cause).1 :=
  cancelTask_induct (Unplaced ·) h fun c =>
    Unplaced.tellCancel (s := { s with cancels := c }) (h.same rfl rfl) (ended.same rfl rfl) cfg env key

theorem Unplaced.cancelOne {s : PipelineState} (h : Unplaced s) (ended : s.LogsEnded) (cfg : PipelineConfig)
    (env : PipelineEnv) (key : Key) : Unplaced (s.cancelOne cfg env key) :=
  h.cancelTask ended cfg env key unawaitedReason

theorem Unplaced.cancelEach (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), Unplaced s → s.LogsEnded →
      Unplaced (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s h _; exact h
  | cons key rest ih => intro s h ended; exact ih _ (h.cancelOne ended cfg env key) (ended.cancelOne cfg env key)

theorem Unplaced.drive {s : PipelineState} (h : Unplaced s) (ended : s.LogsEnded) (cfg : PipelineConfig)
    (env : PipelineEnv) (driver : FlowDriverState) (made : List Task) : Unplaced (s.drive cfg env driver made) := by
  unfold PipelineState.drive
  dsimp only
  have moved : Unplaced (s.withDriver cfg env driver) := h.same rfl rfl
  have movedEnded : (s.withDriver cfg env driver).LogsEnded := ended.same rfl rfl
  exact Unplaced.cancelEach cfg env _ _ (moved.withQueue movedEnded cfg env (QueueState.Arrived.extend _ _ _).toMoved.log)
    (movedEnded.withQueue cfg env _)

theorem Unplaced.taskCall {s : PipelineState} (h : Unplaced s) (ended : s.LogsEnded) (cfg : PipelineConfig)
    (env : PipelineEnv) (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key)
    (after : List Key) (params : String) : Unplaced (s.taskCall cfg env call decl unit asked after params) := by
  unfold PipelineState.taskCall
  split
  · exact h.same rfl rfl
  · rename_i node _
    exact Unplaced.drive (s := { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made }) (h.same rfl rfl)
      (ended.same rfl rfl) cfg env (s.driver.add call node.key env.task.cancelUnawaited) [env.task]

theorem Unplaced.poll {s : PipelineState} (h : Unplaced s) (cfg : PipelineConfig) (key : Key) :
    Unplaced (s.poll cfg key) := by
  unfold PipelineState.poll
  split
  · exact h
  · split
    · exact h.same rfl rfl
    · exact h

theorem Unplaced.asks {s t : PipelineState} (h : Unplaced s) (step : AsksStep s t) : Unplaced t :=
  h.same (by rw [step.shape]) (by rw [step.shape])

/-- A notice of flow code appends one notice to `notes`, with no ticket exactly when the run holds
its key. -/
theorem notify_appended (cfg : PipelineConfig) (s : PipelineState) (key : Key) (id : NoticeId) (text : String) :
    ∃ ticket, (s.notify cfg key id text).notes = s.notes ++ [⟨key, id, text, ticket⟩]
      ∧ (ticket = none ↔ s.holds key = true) := by
  cases holding : s.holds key with
  | true => exact ⟨none, by rw [notify_held cfg s key id text holding]; rfl, by simp⟩
  | false => exact ⟨_, notify_notes cfg s key id text holding, by simp⟩

theorem Unplaced.notify {s : PipelineState} (h : Unplaced s) (cfg : PipelineConfig) (key : Key)
    (id : NoticeId) (text : String) : Unplaced (s.notify cfg key id text) := by
  have queue := notify_queue cfg s key id text
  obtain ⟨ticket, notes, holds⟩ := notify_appended cfg s key id text
  intro i note held none_
  have endedSame : (s.notify cfg key id text).endedKey note.key = s.endedKey note.key := by
    unfold PipelineState.endedKey; rw [queue]
  rw [endedSame]
  rw [notes] at held
  by_cases lt : i < s.notes.length
  · rw [List.getElem?_append_left lt] at held
    exact h i note held none_
  · rw [List.getElem?_append_right (Nat.le_of_not_lt lt)] at held
    cases d : i - s.notes.length with
    | zero =>
      rw [d] at held
      simp only [List.getElem?_cons_zero, Option.some.injEq] at held
      subst held
      have holding := holds.mp none_
      exact Bool.eq_false_iff.mpr fun e => by simp [PipelineState.holds, e] at holding
    | succ k =>
      rw [d] at held
      simp at held

/-- In every state a run reaches, each notice of flow code with no ticket is of a key whose end or
deferral the queue's log does not tell of, so of a key the run holds (`holds_of_unticketed`). -/
theorem Reachable.unplaced {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) : Unplaced s := by
  induction h with
  | start => intro i note held; simp [initial] at held
  | called env call decl unit asked after params _ reached _ _ ih => exact ih.taskCall reached.logsEnded cfg env call decl unit asked after params
  | refused env call decl unit asked after params _ reached _ ih => exact ih.taskCall reached.logsEnded cfg env call decl unit asked after params
  | createTop env _ ih => exact ih.drive ‹Reachable cfg _ _ _›.logsEnded cfg env _ _
  | create env _ _ _ ih => exact ih.drive ‹Reachable cfg _ _ _›.logsEnded cfg env _ _
  | wait env _ _ _ _ ih => exact ih.drive ‹Reachable cfg _ _ _›.logsEnded cfg env _ _
  | give env _ ih => exact ih.drive ‹Reachable cfg _ _ _›.logsEnded cfg env _ _
  | cancelled env _ _ ih => exact ih.drive ‹Reachable cfg _ _ _›.logsEnded cfg env _ _
  | ended env _ _ _ ih => exact ih.drive ‹Reachable cfg _ _ _›.logsEnded cfg env _ _
  | closeStuck env _ _ ih => exact ih.drive ‹Reachable cfg _ _ _›.logsEnded cfg env _ _
  | endStuck env _ _ ih => exact ih.drive ‹Reachable cfg _ _ _›.logsEnded cfg env _ _
  | cancelRest env _ ih => exact ih.drive ‹Reachable cfg _ _ _›.logsEnded cfg env _ _
  | closeRest env _ ih => exact ih.drive ‹Reachable cfg _ _ _›.logsEnded cfg env _ _
  | read env _ _ _ _ ih => exact ih.drive ‹Reachable cfg _ _ _›.logsEnded cfg env _ _
  | nextItem env _ _ _ ih => exact ih.drive ‹Reachable cfg _ _ _›.logsEnded cfg env _ _
  | arrivals env _ _ _ _ ih => exact ih.drive ‹Reachable cfg _ _ _›.logsEnded cfg env _ _
  | addSource env _ _ _ _ ih => exact ih.drive ‹Reachable cfg _ _ _›.logsEnded cfg env _ _
  | nextArrival env _ _ _ ih => exact ih.drive ‹Reachable cfg _ _ _›.logsEnded cfg env _ _
  | closeArrivals env _ _ ih => exact ih.drive ‹Reachable cfg _ _ _›.logsEnded cfg env _ _
  | started env _ _ _ ih => exact ih.drive ‹Reachable cfg _ _ _›.logsEnded cfg env _ _
  | pass env reached ih => exact ih.withQueue reached.logsEnded cfg env (QueueState.Arrived.pass _ _ _ _).toMoved.log
  | done env _ _ _ reached _ _ _ _ _ _ ih => exact ih.withQueue reached.logsEnded cfg env (QueueState.Moved.done _ _ _ _ _ _ _).log
  | giveUp env reached ih => exact ih.withQueue reached.logsEnded cfg env (QueueState.Arrived.giveUp _ _).toMoved.log
  | take _ _ _ _ _ _ ih => exact ih.same rfl rfl
  | ask _ _ _ _ _ ih => exact ih.same rfl rfl
  | emit _ _ _ _ _ _ ih => exact ih.same rfl rfl
  | poll key _ _ _ ih => exact ih.poll cfg key
  | reserve _ _ _ _ ih => exact ih.same rfl rfl
  | stop _ ih => exact ih.same rfl rfl
  | settle _ _ _ _ ih => exact ih.same rfl rfl
  | personNotice _ _ _ ih => exact ih.same rfl rfl
  | notify key id text _ ih => exact ih.notify cfg key id text
  | question _ _ _ _ _ _ _ ih => exact ih.same rfl rfl
  | @pollAsk _ _ s key written _ _ _ ih => exact ih.asks (pollAsk_step cfg s key written)
  | handAnswer _ _ _ _ _ _ _ ih => exact ih.same rfl rfl
  | @answer _ _ s key number text _ ih => exact ih.asks (answer_step cfg s key number text)
  | @closeAsked _ _ s env ready now lost _ ih => exact ih.asks (closeAsked_step cfg s env ready now lost)
  | awaitOutcome env _ _ _ reached _ _ ih => exact ih.drive reached.logsEnded cfg env _ _
  | @deadline _ _ s env call seconds inside reached ih =>
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact ih.drive reached.logsEnded cfg env _ _
  | clock env reached ih => exact ih.drive reached.logsEnded cfg env _ _
  | attach env reached ih => exact ih.drive reached.logsEnded cfg env _ _
  | dueRecorded env reached ih => exact ih.drive reached.logsEnded cfg env _ _
  | readNotices _ _ ih => exact ih
  | cancelTask env key reason reached _ ih => exact ih.cancelTask reached.logsEnded cfg env key reason
  | resume _ _ _ _ _ => intro i note held; simp [PipelineState.resume] at held

/-! ## In the order sent -/

/-- The run writes the notices of a key in the order flow code sent them: no notice of `notes` has a
ticket while an earlier notice of its key has none. -/
def InOrder (s : PipelineState) : Prop :=
  ∀ (i j : Nat) (first later : FlowNotice), i < j → s.notes[i]? = some first → s.notes[j]? = some later →
    first.key = later.key → first.ticket = none → later.ticket = none

theorem InOrder.same {s t : PipelineState} (h : InOrder s) (notes : t.notes = s.notes) : InOrder t := by
  intro i j first later lt atI atJ
  rw [notes] at atI atJ
  exact h i j first later lt atI atJ

theorem InOrder.placeWritten {s : PipelineState} (h : InOrder s) (cfg : PipelineConfig) (key : Key) :
    InOrder (s.place cfg key) := by
  intro i j first later lt atI atJ same none_
  obtain ⟨srcI, differ⟩ := place_unticketed cfg s key atI none_
  obtain ⟨source, atSrc⟩ := place_source cfg s key atJ
  obtain ⟨placed, at_, which⟩ := (placeAll_each (s.noticeLife cfg key) key (cfg.maxNotices key) (cfg.maxLength key)
    s.notes (s.noticesOf cfg key)).2 j source atSrc
  have is : placed = later := by
    have : (s.place cfg key).notes[j]? = some placed := at_
    rw [atJ] at this
    exact (Option.some.inj this).symm
  rcases which with keep | ⟨its, _, ticket, shape, _⟩
  · rw [← is, keep]
    exact h i j first source lt srcI atSrc (by rw [same, ← is, keep]) none_
  · exfalso
    apply differ (.inl rfl)
    rw [same, ← is, shape]
    exact its

theorem InOrder.place {s : PipelineState} (h : InOrder s) (cfg : PipelineConfig) (key : Key) {fails : Bool} :
    InOrder (s.place cfg key fails) := by
  cases fails
  · exact h.placeWritten cfg key
  · by_cases closed : Notices.closed (s.noticesOf cfg key) = true
    · intro i j first later lt atI atJ same none_
      obtain ⟨srcI, differ⟩ := place_unticketed cfg s key atI none_
      obtain ⟨source, atSrc⟩ := place_source cfg s key atJ
      obtain ⟨placed, at_, which⟩ := (decideAll_each (s.noticeLife cfg key) key (cfg.maxNotices key) (cfg.maxLength key)
        (s.noticesOf cfg key) closed s.notes).2 j source atSrc
      have is : placed = later := by
        have : (s.place cfg key true).notes[j]? = some placed := by rw [place_failed_notes, ite_eq_left closed]; exact at_
        rw [atJ] at this
        exact (Option.some.inj this).symm
      rcases which with keep | ⟨its, _, _, shape, _⟩
      · rw [← is, keep]
        exact h i j first source lt srcI atSrc (by rw [same, ← is, keep]) none_
      · exfalso
        apply differ (.inr closed)
        rw [same, ← is, shape]
        exact its
    · exact h.same (by rw [place_failed_notes, ite_eq_right closed])

theorem InOrder.handle {s : PipelineState} (h : InOrder s) (cfg : PipelineConfig) (env : PipelineEnv)
    (event : QueueEvent) : InOrder (handle cfg env s event) := by
  rcases handle_shape cfg env s event with same | ⟨y, key, fails, notes, is⟩
  · exact h.same same
  · rw [is]
    exact (h.same notes).place cfg key

theorem InOrder.handleAll (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState), InOrder s →
      InOrder (events.foldl (PipelineState.handle cfg env) s) := by
  intro events
  induction events with
  | nil => intro s h; exact h
  | cons event rest ih => intro s h; exact ih _ (h.handle cfg env event)

theorem InOrder.withQueue {s : PipelineState} (h : InOrder s) (cfg : PipelineConfig) (env : PipelineEnv)
    (q : QueueState) : InOrder (s.withQueue cfg env q) :=
  InOrder.handleAll cfg env _ { s with queue := q } (h.same rfl)

theorem InOrder.tellCancel {s : PipelineState} (h : InOrder s) (cfg : PipelineConfig) (env : PipelineEnv)
    (key : Key) : InOrder (s.tellCancel cfg env key) := by
  unfold PipelineState.tellCancel
  dsimp only
  split
  · exact (h.withQueue cfg env _).same rfl
  · exact h.withQueue cfg env _

theorem InOrder.cancelTask {s : PipelineState} (h : InOrder s) (cfg : PipelineConfig) (env : PipelineEnv)
    (key : Key) (reason : String) : InOrder (s.cancelTask cfg env key reason cause).1 :=
  cancelTask_induct (InOrder ·) h fun c => InOrder.tellCancel (s := { s with cancels := c }) (h.same rfl) cfg env key

theorem InOrder.cancelOne {s : PipelineState} (h : InOrder s) (cfg : PipelineConfig) (env : PipelineEnv)
    (key : Key) : InOrder (s.cancelOne cfg env key) :=
  h.cancelTask cfg env key unawaitedReason

theorem InOrder.cancelEach (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), InOrder s → InOrder (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s h; exact h
  | cons key rest ih => intro s h; exact ih _ (h.cancelOne cfg env key)

theorem InOrder.drive {s : PipelineState} (h : InOrder s) (cfg : PipelineConfig) (env : PipelineEnv)
    (driver : FlowDriverState) (made : List Task) : InOrder (s.drive cfg env driver made) := by
  unfold PipelineState.drive
  dsimp only
  exact InOrder.cancelEach cfg env _ _ ((h.same (t := s.withDriver cfg env driver) rfl).withQueue cfg env _)

theorem InOrder.taskCall {s : PipelineState} (h : InOrder s) (cfg : PipelineConfig) (env : PipelineEnv)
    (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) :
    InOrder (s.taskCall cfg env call decl unit asked after params) := by
  unfold PipelineState.taskCall
  split
  · exact h.same rfl
  · rename_i node _
    exact InOrder.drive (s := { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made }) (h.same rfl) cfg env
      (s.driver.add call node.key env.task.cancelUnawaited) [env.task]

theorem InOrder.poll {s : PipelineState} (h : InOrder s) (cfg : PipelineConfig) (key : Key) :
    InOrder (s.poll cfg key) := by
  unfold PipelineState.poll
  split
  · exact h
  · split
    · exact h.same rfl
    · exact h

theorem InOrder.asks {s t : PipelineState} (h : InOrder s) (step : AsksStep s t) : InOrder t :=
  h.same (by rw [step.shape])

/-- A notice of flow code keeps the order: it has no ticket when an earlier notice of its key has
none, for the run holds the key then. -/
theorem InOrder.notify {s : PipelineState} (h : InOrder s) (unplaced : Unplaced s) (cfg : PipelineConfig)
    (key : Key) (id : NoticeId) (text : String) : InOrder (s.notify cfg key id text) := by
  obtain ⟨ticket, notes, holds⟩ := notify_appended cfg s key id text
  intro i j first later lt atI atJ same none_
  rw [notes] at atI atJ
  by_cases below : j < s.notes.length
  · rw [List.getElem?_append_left below] at atJ
    rw [List.getElem?_append_left (by omega)] at atI
    exact h i j first later lt atI atJ same none_
  · rw [List.getElem?_append_right (Nat.le_of_not_lt below)] at atJ
    cases d : j - s.notes.length with
    | zero =>
      rw [d] at atJ
      simp only [List.getElem?_cons_zero, Option.some.injEq] at atJ
      subst atJ
      have iBelow : i < s.notes.length := by omega
      rw [List.getElem?_append_left iBelow] at atI
      have holding := holds_of_unticketed atI none_ (unplaced i first atI none_)
      rw [same] at holding
      exact holds.mpr holding
    | succ k =>
      rw [d] at atJ
      simp at atJ

/-- In every state a run reaches, the run writes the notices of a key in the order flow code sent
them: a notice has no ticket while an earlier notice of its key has none. -/
theorem Reachable.inOrder {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) : InOrder s := by
  induction h with
  | start => intro i j first later _ atI; simp [initial] at atI
  | called env call decl unit asked after params _ _ _ _ ih => exact ih.taskCall cfg env call decl unit asked after params
  | refused env call decl unit asked after params _ _ _ ih => exact ih.taskCall cfg env call decl unit asked after params
  | createTop env _ ih => exact ih.drive cfg env _ _
  | create env _ _ _ ih => exact ih.drive cfg env _ _
  | wait env _ _ _ _ ih => exact ih.drive cfg env _ _
  | give env _ ih => exact ih.drive cfg env _ _
  | cancelled env _ _ ih => exact ih.drive cfg env _ _
  | ended env _ _ _ ih => exact ih.drive cfg env _ _
  | closeStuck env _ _ ih => exact ih.drive cfg env _ _
  | endStuck env _ _ ih => exact ih.drive cfg env _ _
  | cancelRest env _ ih => exact ih.drive cfg env _ _
  | closeRest env _ ih => exact ih.drive cfg env _ _
  | read env _ _ _ _ ih => exact ih.drive cfg env _ _
  | nextItem env _ _ _ ih => exact ih.drive cfg env _ _
  | arrivals env _ _ _ _ ih => exact ih.drive cfg env _ _
  | addSource env _ _ _ _ ih => exact ih.drive cfg env _ _
  | nextArrival env _ _ _ ih => exact ih.drive cfg env _ _
  | closeArrivals env _ _ ih => exact ih.drive cfg env _ _
  | started env _ _ _ ih => exact ih.drive cfg env _ _
  | pass env _ ih => exact ih.withQueue cfg env _
  | done env _ _ _ _ _ _ _ _ _ _ ih => exact ih.withQueue cfg env _
  | giveUp env _ ih => exact ih.withQueue cfg env _
  | take _ _ _ _ _ _ ih => exact ih.same rfl
  | ask _ _ _ _ _ ih => exact ih.same rfl
  | emit _ _ _ _ _ _ ih => exact ih.same rfl
  | poll key _ _ _ ih => exact ih.poll cfg key
  | reserve _ _ _ _ ih => exact ih.same rfl
  | stop _ ih => exact ih.same rfl
  | settle _ _ _ _ ih => exact ih.same rfl
  | personNotice _ _ _ ih => exact ih.same rfl
  | notify key id text reached ih => exact ih.notify reached.unplaced cfg key id text
  | question _ _ _ _ _ _ _ ih => exact ih.same rfl
  | @pollAsk _ _ s key written _ _ _ ih => exact ih.asks (pollAsk_step cfg s key written)
  | handAnswer _ _ _ _ _ _ _ ih => exact ih.same rfl
  | @answer _ _ s key number text _ ih => exact ih.asks (answer_step cfg s key number text)
  | @closeAsked _ _ s env ready now lost _ ih => exact ih.asks (closeAsked_step cfg s env ready now lost)
  | awaitOutcome env _ _ _ _ _ _ ih => exact ih.drive cfg env _ _
  | @deadline _ _ s env call seconds inside _ ih =>
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact ih.drive cfg env _ _
  | clock env _ ih => exact ih.drive cfg env _ _
  | attach env _ ih => exact ih.drive cfg env _ _
  | dueRecorded env _ ih => exact ih.drive cfg env _ _
  | readNotices _ _ ih => exact ih
  | cancelTask env key reason _ _ ih => exact ih.cancelTask cfg env key reason
  | resume _ _ _ _ _ => intro i j first later _ atI; simp [PipelineState.resume] at atI

/-! ## Decided at the end -/

/-- Decided at the end: once the queue's log tells of the end or the deferral of the task of `key`,
when the ids `uuid4` made in the current invocation do not collide, every notice flow code sent the
task has a ticket and flow code reads an outcome of it. The run wrote the notices it held at that
event (`place`), and the key's log is closed (`Reachable.ended_closed`), so the life of every notice
written in it ended. -/
theorem Reachable.ended_decided {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) {key : Key}
    (ended : s.endedKey key = true) {i : Nat} {note : FlowNotice} (held : s.notes[i]? = some note)
    (its : note.key = key) : (∃ ticket, note.ticket = some ticket) ∧ ∃ o, s.outcomeOf cfg i = some o := by
  have ticketed : ∃ ticket, note.ticket = some ticket := by
    cases ticket : note.ticket with
    | some t => exact ⟨t, rfl⟩
    | none =>
      have open_ := h.unplaced i note held ticket
      rw [its, ended] at open_
      cases open_
  obtain ⟨ticket, is⟩ := ticketed
  refine ⟨⟨ticket, is⟩, ?_⟩
  rw [outcomeOf_of held, is]
  cases ticket with
  | error reason => exact ⟨_, rfl⟩
  | ok n =>
    obtain ⟨l, sent⟩ := h.ticketsSent i note n held is
    have closed := h.ended_closed apart key ended
    rw [← its] at closed
    show ∃ o, Notices.outcome (s.noticesOf cfg note.key) (.ok n) = some o
    cases o : Notices.outcome (s.noticesOf cfg note.key) (.ok n) with
    | some o' => exact ⟨o', rfl⟩
    | none => exact absurd o (Notices.outcome_ended sent (.inl closed))

/-! ## Held -/

/-- Held: in every state a run reaches, a notice of flow code with no ticket is of a key the run
holds (`holds`): the queue's log tells of no start and no end of a task of the key. Flow code reads
no outcome of it. -/
theorem Reachable.unticketed {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) {i : Nat} {note : FlowNotice}
    (held : s.notes[i]? = some note) (none_ : note.ticket = none) :
    s.holds note.key = true ∧ s.outcomeOf cfg i = none :=
  ⟨holds_of_unticketed held none_ (h.unplaced i note held none_), by rw [outcomeOf_of held, none_]; rfl⟩

/-- In the order sent: in every state a run reaches, a notice of a key that the run holds comes
after every notice of the key that it wrote. A later notice of the key has no ticket while an
earlier one has none, so the run writes a notice it held before any notice of its key sent after
it; and as it writes the notices it held, it writes them in the order flow code sent them
(`start_writes`). -/
theorem Reachable.held_first {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) {i j : Nat} {first later : FlowNotice} (lt : i < j)
    (atFirst : s.notes[i]? = some first) (atLater : s.notes[j]? = some later) (same : first.key = later.key)
    (held : first.ticket = none) : later.ticket = none :=
  h.inOrder i j first later lt atFirst atLater same held

/-- A notice of flow code while the run holds its key adds no row to any notices log: the run keeps
it in `notes` with no ticket. -/
theorem notify_held_rows (cfg : PipelineConfig) (s : PipelineState) (key : Key) (id : NoticeId) (text : String)
    (holding : s.holds key = true) :
    (∀ other, (s.notify cfg key id text).noticesOf cfg other = s.noticesOf cfg other)
      ∧ (s.notify cfg key id text).notes = s.notes ++ [⟨key, id, text, none⟩] := by
  rw [notify_held cfg s key id text holding]
  exact ⟨fun _ => rfl, rfl⟩

/-- What the run writes as it places the notices it holds for `key` in a state that has the notices
logs, the notices, the queue and the last journal rows of `s`. -/
theorem place_writes {cfg : PipelineConfig} {s y : PipelineState} (ended : y.LogsEnded) (key : Key)
    (notices : y.notices = s.notices) (notes : y.notes = s.notes) (queue : y.queue = s.queue)
    (lastRows : y.lastRows = s.lastRows) :
    (y.place cfg key).noticesOf cfg key = (placeAll (s.noticeLife cfg key) key (cfg.maxNotices key) (cfg.maxLength key)
        (s.noticesOf cfg key) s.notes).1
      ∧ (y.place cfg key).notes = (placeAll (s.noticeLife cfg key) key (cfg.maxNotices key) (cfg.maxLength key)
        (s.noticesOf cfg key) s.notes).2 := by
  have log : y.noticesOf cfg key = s.noticesOf cfg key := by unfold noticesOf noticesLog; rw [notices]
  have life : y.noticeLife cfg key = s.noticeLife cfg key := by
    unfold noticeLife skippedKey
    rw [queue, lastRows, log]
  refine ⟨?_, ?_⟩
  · rw [place_noticesOf_eq ended, ite_eq_left rfl, life, log, notes]
  · show (placeAll (y.noticeLife cfg key) key (cfg.maxNotices key) (cfg.maxLength key) (y.noticesOf cfg key) y.notes).2 = _
    rw [life, log, notes]

/-- At the `start` event of a task, whether or not the begin of its life of emitted rows fails, and
when the append does not fail, the run writes every notice it holds for the task's key into the
key's notices log, in the order flow code sent them (`placeAll`), each as `Notices.notify` writes it
with its id taking effect in `noticeLife`, the current life of the log while the log is open; each
notice keeps its place in `notes` and gets its ticket. -/
theorem start_places_life (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (ended : s.LogsEnded)
    (task : Task) (attempt running slots : Nat) (writes : env.placeFails task.key = false) :
    (handle cfg env s (.start task attempt running slots)).noticesOf cfg task.key
        = (placeAll (s.noticeLife cfg task.key) task.key (cfg.maxNotices task.key) (cfg.maxLength task.key)
            (s.noticesOf cfg task.key) s.notes).1
      ∧ (handle cfg env s (.start task attempt running slots)).notes
        = (placeAll (s.noticeLife cfg task.key) task.key (cfg.maxNotices task.key) (cfg.maxLength task.key)
            (s.noticesOf cfg task.key) s.notes).2
      ∧ (Notices.closed (s.noticesOf cfg task.key) = false →
          s.noticeLife cfg task.key = some (Notices.life (s.noticesOf cfg task.key))) := by
  have life : Notices.closed (s.noticesOf cfg task.key) = false →
      s.noticeLife cfg task.key = some (Notices.life (s.noticesOf cfg task.key)) := by
    intro open_
    unfold noticeLife
    simp [open_]
  simp only [PipelineState.handle, writes]
  split
  · split
    · obtain ⟨log, notes⟩ := place_writes (cfg := cfg) (s := s)
        (y := s.withEmitted cfg task.key (Emitted.begin task.fingerprint _)) (ended.withEmitted cfg _ _) task.key
        rfl rfl rfl rfl
      exact ⟨log, notes, life⟩
    · obtain ⟨log, notes⟩ := place_writes (cfg := cfg) (s := s) (y := s) ended task.key rfl rfl rfl rfl
      exact ⟨log, notes, life⟩
  · split
    · obtain ⟨log, notes⟩ := place_writes (cfg := cfg) (s := s)
        (y := (s.beginLife cfg task).mark task.key
          (journalRows cfg.format s.journal).length)
        (((ended.withEmitted cfg _ _).same rfl rfl).same rfl rfl) task.key rfl rfl rfl rfl
      exact ⟨log, notes, life⟩
    · obtain ⟨log, notes⟩ := place_writes (cfg := cfg) (s := s)
        (y := s.mark task.key (journalRows cfg.format s.journal).length) (ended.same rfl rfl) task.key rfl rfl rfl rfl
      exact ⟨log, notes, life⟩

/-- Open at every start: in every state a run reaches, when the ids `uuid4` made in the current
invocation do not collide, as the run handles the `start` event of a task among the events a pass
added, once it handled the events `before` it, the notices log of the task's key is open. The task's
`queued` event, which began the life, comes before its start (`QueuedFirst`), in the pass or before
it. The task runs after the pass, unmarked (`Contraagent.Reachable.pass_starts_run`), so no event of
the queue's log ends or defers a task of its key (`touches_queued`). A task of the key that the queue
held before the pass, unmarked, had the log open (`Reachable.awaitsKept`): a cancel ends the life only
of a task that runs, which it marks, and a marked task does not start again. No call of the queue
but a pass reports a start (`QueueState.Calm`), so every `start` event the run handles is a pass's. -/
theorem Reachable.start_open {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) (env : PipelineEnv)
    {before after : List QueueEvent} {task : Task} {attempt running slots : Nat}
    (split : addedEvents s.queue (Contraagent.pass cfg.queue (s.queueEnv cfg env) env.now s.queue)
      = before ++ .start task attempt running slots :: after) :
    Notices.closed ((before.foldl (handle cfg env)
      { s with queue := Contraagent.pass cfg.queue (s.queueEnv cfg env) env.now s.queue }).noticesOf cfg task.key)
      = false := by
  have reached := h.components.queue
  obtain ⟨keyed, once⟩ := (Reachable.pass env h).logApart apart
  rw [withQueue_log] at keyed once
  have qReached := Contraagent.Reachable.passed (s.queueEnv cfg env) env.now _ reached
  have moved := (QueueState.Arrived.pass cfg.queue (s.queueEnv cfg env) env.now s.queue).toMoved
  have kept := QueueState.Kept.pass cfg.queue (s.queueEnv cfg env) env.now s.queue
  have runsAfter := reached.pass_starts_run (s.queueEnv cfg env) env.now
  generalize Contraagent.pass cfg.queue (s.queueEnv cfg env) env.now s.queue = q at split qReached moved kept runsAfter keyed once ⊢
  have grew : s.queue.log <:+ q.log := moved.log
  have logIs := addedEvents_suffix grew
  -- The task runs after the pass, unmarked.
  obtain ⟨added, isAdded, runs⟩ := runsAfter
  have addedIs : added = (addedEvents s.queue q).reverse :=
    List.append_cancel_right (isAdded.symm.trans logIs)
  obtain ⟨e, eRuns, eTask, eUnmarked⟩ := runs task attempt running slots (by rw [addedIs, split]; simp)
  have held : e ∈ q.queued ++ q.running := List.mem_append_right _ eRuns
  have came := came_of reached grew moved (fun x mem => .inl (kept.queued x mem)) kept.running e held
  have steps := handleAll_noticesOf cfg env task.key before { s with queue := q } (h.logsEnded.same rfl rfl)
  have within : ∀ event ∈ before, event ∈ addedEvents s.queue q := fun event mem => by
    rw [split]; exact List.mem_append_left _ mem
  -- Every event of the call that touches the key is a `queued` event.
  have onlyQueued : ∀ event ∈ before, event.touches task.key = true → ∃ t, event = .queued t := by
    intro event mem touch
    have inLog : event ∈ q.log := by
      rw [logIs]; exact List.mem_append_left _ (List.mem_reverse.mpr (within event mem))
    rw [← eTask] at touch
    exact touches_queued qReached (List.suffix_refl _) keyed held inLog touch
  -- A `queued` event of the key among the events of the call is the only one of the key.
  have fresh : ∀ t, t.key = task.key → QueueEvent.queued t ∈ addedEvents s.queue q →
      ∀ t', t'.key = task.key → QueueEvent.queued t' ∉ s.queue.log := by
    intro t tKey tMem t' t'Key old
    have new : 1 ≤ queuedOf task.key (addedEvents s.queue q).reverse := queuedOf_pos (List.mem_reverse.mpr tMem) tKey
    have was : 1 ≤ queuedOf task.key s.queue.log := queuedOf_pos old t'Key
    have total := queuedOf_append task.key (addedEvents s.queue q).reverse s.queue.log
    rw [← logIs] at total
    have := once task.key
    omega
  rcases came.1 with ⟨o, oHeld, oKey, oMark⟩ | ⟨_, _, t, tKey, tMem⟩
  · -- A task the queue held before the pass: no event the pass reported touches its key.
    have quiet : ∀ event ∈ before, event.touches task.key = false := by
      intro event mem
      cases touch : event.touches task.key with
      | false => rfl
      | true =>
        exfalso
        obtain ⟨t, rfl⟩ := onlyQueued event mem touch
        obtain ⟨told, _, toldKey, toldIn⟩ := reached.accepted o oHeld
        exact fresh t (by simpa [QueueEvent.touches] using touch) (within _ mem) told
          (by rw [toldKey, oKey, eTask]) toldIn
    obtain ⟨rows, is, quietRows⟩ := steps.quiet quiet
    show Notices.closed _ = false
    rw [is, closed_quiet _ _ quietRows]
    have opened := (h.awaitsKept apart).opened o oHeld (by rw [oMark]; exact eUnmarked)
    rwa [oKey, eTask] at opened
  · -- A task the pass was given: its `queued` event comes before its start, in the pass.
    have first := qReached.queued_first
    rw [logIs, split] at first
    have shape : (before ++ QueueEvent.start task attempt running slots :: after).reverse ++ s.queue.log
        = after.reverse ++ QueueEvent.start task attempt running slots :: (before.reverse ++ s.queue.log) := by simp
    rw [shape] at first
    obtain ⟨t', t'Key, t'In⟩ := first.of_split task.key rfl
    have inBefore : QueueEvent.queued t' ∈ before := by
      rcases List.mem_append.mp t'In with new | old
      · exact List.mem_reverse.mp new
      · exact absurd old (fresh t (by rw [tKey, eTask]) tMem t' t'Key)
    exact steps.opened onlyQueued (.inr ⟨t', t'Key, inBefore⟩)

/-- At the `start` event of a task, among the events a pass added in a state a run reaches, when the
ids `uuid4` made in the current invocation do not collide: whether or not the begin of its life of
emitted rows fails, the run writes every notice it holds for the task's key into the key's notices
log, in the order flow code sent them (`placeAll`), each as `Notices.notify` writes it with its id
taking effect in the current life of the log, which is open (`Reachable.start_open`); each notice
keeps its place in `notes` and gets its ticket (`start_places`). This holds when the append of their
rows does not fail; when it fails, the run holds them still (`Reachable.start_failed`). -/
theorem Reachable.start_writes {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) (env : PipelineEnv)
    {before after : List QueueEvent} {task : Task} {attempt running slots : Nat}
    (split : addedEvents s.queue (Contraagent.pass cfg.queue (s.queueEnv cfg env) env.now s.queue)
      = before ++ .start task attempt running slots :: after) (writes : env.placeFails task.key = false) :
    let y := before.foldl (handle cfg env) { s with queue := Contraagent.pass cfg.queue (s.queueEnv cfg env) env.now s.queue }
    (handle cfg env y (.start task attempt running slots)).noticesOf cfg task.key
        = (placeAll (some (Notices.life (y.noticesOf cfg task.key))) task.key (cfg.maxNotices task.key)
            (cfg.maxLength task.key) (y.noticesOf cfg task.key) y.notes).1
      ∧ (handle cfg env y (.start task attempt running slots)).notes
        = (placeAll (some (Notices.life (y.noticesOf cfg task.key))) task.key (cfg.maxNotices task.key)
            (cfg.maxLength task.key) (y.noticesOf cfg task.key) y.notes).2 := by
  intro y
  have ended : y.LogsEnded := LogsEnded.handleAll cfg env before _ (h.logsEnded.same rfl rfl)
  obtain ⟨log, notes, life⟩ := start_places_life cfg env y ended task attempt running slots writes
  rw [life (h.start_open apart env split)] at log notes
  exact ⟨log, notes⟩

/-! ## An append of the notices the run held that fails -/

/-- The run's place of the notices it holds for `key` whose append failed, in a state whose log of
the key is open: no log gains a row, and `notes` stays as it was. -/
theorem place_failed_open {cfg : PipelineConfig} {y : PipelineState} {key : Key}
    (open_ : Notices.closed (y.noticesOf cfg key) = false) :
    (y.place cfg key true).notices = y.notices ∧ (y.place cfg key true).notes = y.notes := by
  refine ⟨rfl, ?_⟩
  rw [place_failed_notes, open_]
  rfl

/-- The run's place of the notices it holds for `key` whose append failed, in a state whose log of
the key is closed: the log stays as it is, and each notice of the key with no ticket gets, at its
place, the ticket the append would have given it, which no row records: a refusal for a life that
ended, or `reused`, a refusal the log lacks the row of; or the ticket of the notice of its id that the
life the id takes effect in holds. Flow code reads an outcome of it at once. -/
theorem place_failed_closed {cfg : PipelineConfig} {y : PipelineState} {key : Key}
    (ended : Notices.closed (y.noticesOf cfg key) = true) {i : Nat} {note : FlowNotice}
    (held : y.notes[i]? = some note) (its : note.key = key) (none_ : note.ticket = none) :
    (y.place cfg key true).noticesOf cfg key = y.noticesOf cfg key
      ∧ ∃ ticket, (y.place cfg key true).notes[i]? = some { note with ticket := some ticket }
        ∧ ((∃ reason, (reason = .ended ∨ reason = .reused) ∧ ticket = .error reason)
          ∨ ∃ l record, y.noticeLife cfg key = some l
            ∧ Notices.named l note.id (y.noticesOf cfg key) = some (record, ticket))
        ∧ ∃ o, (y.place cfg key true).outcomeOf cfg i = some o := by
  obtain ⟨placed, at_, which⟩ := (decideAll_each (y.noticeLife cfg key) key (cfg.maxNotices key) (cfg.maxLength key)
    (y.noticesOf cfg key) ended y.notes).2 i note held
  have at' : (y.place cfg key true).notes[i]? = some placed := by
    rw [place_failed_notes, ite_eq_left ended]; exact at_
  rcases which with same | ⟨_, _, ticket, shape, how, named⟩
  · subst same
    exact absurd its ((place_unticketed cfg y key at' none_).2 (.inr ended))
  subst shape
  replace at_ := at'
  refine ⟨rfl, ticket, at_, how, ?_⟩
  rw [outcomeOf_of at_]
  show ∃ o, Notices.outcome (y.noticesOf cfg note.key) ticket = some o
  cases ticket with
  | error reason => exact ⟨_, rfl⟩
  | ok n =>
    obtain ⟨l, sent⟩ := named n rfl
    rw [its]
    cases o : Notices.outcome (y.noticesOf cfg key) (.ok n) with
    | some o' => exact ⟨o', rfl⟩
    | none => exact absurd o (Notices.outcome_ended sent (.inl ended))

/-- Held still: at the `start` event of a task among the events a pass added, in a state a run
reaches when the ids `uuid4` made in the current invocation do not collide, when the append of the
notices the run holds for the task's key fails (`PipelineEnv.placeFails`): no notices log gains a
row, and `notes` stays as it was. Each notice of the key the run held keeps no ticket, so flow code
reads no outcome of it (`Reachable.unticketed`), and the run holds every later notice of the key
too (`holds`), to write them in the order sent at the task's next start or after its end. -/
theorem Reachable.start_failed {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) (env : PipelineEnv)
    {before after : List QueueEvent} {task : Task} {attempt running slots : Nat}
    (split : addedEvents s.queue (Contraagent.pass cfg.queue (s.queueEnv cfg env) env.now s.queue)
      = before ++ .start task attempt running slots :: after) (fails : env.placeFails task.key = true) :
    let y := before.foldl (handle cfg env) { s with queue := Contraagent.pass cfg.queue (s.queueEnv cfg env) env.now s.queue }
    (handle cfg env y (.start task attempt running slots)).notices = y.notices
      ∧ (handle cfg env y (.start task attempt running slots)).notes = y.notes := by
  intro y
  have open_ := h.start_open apart env split
  simp only [PipelineState.handle, fails]
  split
  · split
    · exact place_failed_open (y := y.withEmitted cfg task.key (Emitted.begin task.fingerprint _)) open_
    · exact place_failed_open (y := y) open_
  · split
    · exact place_failed_open (y := (y.beginLife cfg task).mark
        task.key (journalRows cfg.format y.journal).length) open_
    · exact place_failed_open (y := y.mark task.key (journalRows cfg.format y.journal).length) open_

/-- Decided at the end: at the end of a task, when the append of the notices the run holds for its
key fails (`PipelineEnv.placeFails`), the key's log gains the end of its life and no row of them;
each notice of the key the run held gets, at its place, the ticket that `place_failed_closed` says,
and flow code reads an outcome of it at once. -/
theorem ended_failed (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (ended : s.LogsEnded)
    (r : TaskResult) (a : Nat) (fails : env.placeFails r.task.key = true) {i : Nat} {note : FlowNotice}
    (held : s.notes[i]? = some note) (its : note.key = r.task.key) (none_ : note.ticket = none) :
    (handle cfg env s (.ended r a)).noticesOf cfg r.task.key = Notices.close (s.noticesOf cfg r.task.key)
      ∧ ∃ ticket, (handle cfg env s (.ended r a)).notes[i]? = some { note with ticket := some ticket }
        ∧ ∃ o, (handle cfg env s (.ended r a)).outcomeOf cfg i = some o := by
  have closedIs : (((s.finishLife cfg r.task.key).withNotices cfg r.task.key Notices.close).unmarkEnded r.task.key).noticesOf
      cfg r.task.key = Notices.close (s.noticesOf cfg r.task.key) := by
    show ((s.finishLife cfg r.task.key).withNotices cfg r.task.key Notices.close).noticesOf cfg r.task.key = _
    rw [withNotices_noticesOf (ended.finishLife cfg _) _ _ _ Notices.close_grows, ite_eq_left rfl]
    rfl
  obtain ⟨log, ticket, at_, _, o, read⟩ := place_failed_closed (closed_after_close ended r.task.key) held its none_
    (y := ((s.finishLife cfg r.task.key).withNotices cfg r.task.key Notices.close).unmarkEnded r.task.key)
  show (_ : PipelineState).noticesOf cfg r.task.key = _ ∧ _
  simp only [PipelineState.handle, fails]
  exact ⟨by rw [log, closedIs], ticket, at_, o, read⟩

/-- Before any take: once the queue's log tells of a start of the task of `key`, each notice flow
code sent the task has its ticket, unless the append of the notices the run held failed as the task
started (`Reachable.start_failed`). Then the run holds such a notice still (`holds`), flow code reads
no outcome of it, and every notice of the key sent after it has no ticket either: the run writes
them in the order sent at the task's next start, or after its end. The append failing changes this
promise: with no failure, the run writes every notice it holds for the key as the task starts, and
each gets its ticket (`start_places`, `Reachable.start_writes`). -/
theorem Reachable.started_placed {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) {key : Key} {i : Nat} {note : FlowNotice}
    (held : s.notes[i]? = some note) (its : note.key = key) :
    (∃ ticket, note.ticket = some ticket)
      ∨ (s.holds key = true ∧ s.outcomeOf cfg i = none
        ∧ ∀ j later, i < j → s.notes[j]? = some later → later.key = key → later.ticket = none) := by
  cases ticket : note.ticket with
  | some t => exact .inl ⟨t, rfl⟩
  | none =>
    obtain ⟨holding, unread⟩ := h.unticketed held ticket
    rw [its] at holding
    exact .inr ⟨holding, unread, fun j later lt atLater same =>
      h.held_first lt held atLater (by rw [its, same]) ticket⟩

/-! ## Repeat -/

/-- A notice of flow code keeps the life its key's id takes effect in. -/
theorem notify_noticeLife {cfg : PipelineConfig} {s : PipelineState} (ended : s.LogsEnded) (key other : Key)
    (id : NoticeId) (text : String) :
    (s.notify cfg key id text).noticeLife cfg other = s.noticeLife cfg other := by
  have queue := notify_queue cfg s key id text
  have lastRows : (s.notify cfg key id text).lastRows = s.lastRows := by
    unfold PipelineState.notify
    split <;> rfl
  have log : Notices.closed ((s.notify cfg key id text).noticesOf cfg other) = Notices.closed (s.noticesOf cfg other)
      ∧ Notices.life ((s.notify cfg key id text).noticesOf cfg other) = Notices.life (s.noticesOf cfg other) := by
    cases holding : s.holds key with
    | true => rw [notify_held cfg s key id text holding]; exact ⟨rfl, rfl⟩
    | false =>
      rw [notify_noticesOf ended key other id text holding]
      split
      · rename_i same
        subst same
        exact ⟨Notices.notify_closed _ _ _ _ _ _, Notices.notify_life _ _ _ _ _ _⟩
      · exact ⟨rfl, rfl⟩
  unfold noticeLife skippedKey
  rw [queue, lastRows, log.1, log.2]

/-- Repeat: flow code sends a task, which the run does not hold, a notice with the id `i`, whose
ticket is not `reused`, and sends it again. When the id takes effect in the current life of the
key's log, or in a life that holds a notice of the id (`noticeLife`): with the same text, the second
send adds no row to any log, and flow code reads of it what it reads of the first; with a text that
the log records otherwise, the second is refused `reused`, and the refusal is recorded with the id. -/
theorem Reachable.notify_repeat {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) {key : Key} {i : NoticeId} {text : String} (writes : s.holds key = false)
    (named : s.noticeLife cfg key = some (Notices.life (s.noticesOf cfg key))
      ∨ ∃ l entry, s.noticeLife cfg key = some l ∧ Notices.named l i (s.noticesOf cfg key) = some entry)
    (fresh : (Notices.notify (s.noticeLife cfg key) i text (cfg.maxNotices key) (cfg.maxLength key)
      (s.noticesOf cfg key)).2 ≠ .error .reused) :
    (∀ other, ((s.notify cfg key i text).notify cfg key i text).noticesOf cfg other
        = (s.notify cfg key i text).noticesOf cfg other)
      ∧ ((s.notify cfg key i text).notify cfg key i text).outcomeOf cfg (s.notes.length + 1)
        = ((s.notify cfg key i text).notify cfg key i text).outcomeOf cfg s.notes.length
      ∧ ∀ text', Notices.recorded text' (cfg.maxLength key) ≠ Notices.recorded text (cfg.maxLength key) →
        ((s.notify cfg key i text).notify cfg key i text').noticesOf cfg key
            = (s.notify cfg key i text).noticesOf cfg key
              ++ [.refused .reused (Notices.recorded text' (cfg.maxLength key)).1
                (Notices.recorded text' (cfg.maxLength key)).2 none (some i)]
          ∧ ((s.notify cfg key i text).notify cfg key i text').notes
            = (s.notify cfg key i text).notes ++ [⟨key, i, text', some (.error .reused)⟩] := by
  have ended := h.logsEnded
  have ended₁ := (Reachable.notify key i text h).logsEnded
  have writes₁ : (s.notify cfg key i text).holds key = false := by
    have notesIs := notify_notes cfg s key i text writes
    unfold PipelineState.holds PipelineState.endedKey at writes ⊢
    rw [notify_queue, notesIs, List.any_append]
    simpa using writes
  have life₁ := notify_noticeLife (cfg := cfg) ended key key i text
  have log₁ : (s.notify cfg key i text).noticesOf cfg key
      = (Notices.notify (s.noticeLife cfg key) i text (cfg.maxNotices key) (cfg.maxLength key)
          (s.noticesOf cfg key)).1 := by
    rw [notify_noticesOf ended key key _ _ writes, ite_eq_left rfl]
  have notes₁ := notify_notes cfg s key i text writes
  -- In the life the id takes effect in, a second send of the same text changes nothing.
  obtain ⟨l, isLife, again⟩ : ∃ l, s.noticeLife cfg key = some l
      ∧ Notices.notify (some l) i text (cfg.maxNotices key) (cfg.maxLength key)
          (Notices.notify (some l) i text (cfg.maxNotices key) (cfg.maxLength key) (s.noticesOf cfg key)).1
        = Notices.notify (some l) i text (cfg.maxNotices key) (cfg.maxLength key) (s.noticesOf cfg key) := by
    rcases named with current | ⟨l, ⟨record, ticket⟩, isLife, found⟩
    · rw [current] at fresh
      exact ⟨_, current, Notices.notify_repeat rfl i text _ _ _ fresh⟩
    · rw [isLife] at fresh
      by_cases same : record = Notices.recorded text (cfg.maxLength key)
      · refine ⟨l, isLife, ?_⟩
        rw [Notices.notify_skipped found same, Notices.notify_skipped found same]
      · rw [Notices.notify_reused found same] at fresh
        exact absurd rfl fresh
  rw [isLife] at life₁ log₁ notes₁
  -- The second send, of any text.
  have second : ∀ text', ((s.notify cfg key i text).notify cfg key i text').noticesOf cfg key
        = (Notices.notify (some l) i text' (cfg.maxNotices key) (cfg.maxLength key)
            (Notices.notify (some l) i text (cfg.maxNotices key) (cfg.maxLength key) (s.noticesOf cfg key)).1).1
      ∧ ((s.notify cfg key i text).notify cfg key i text').notes
        = (s.notify cfg key i text).notes ++ [⟨key, i, text', some (Notices.notify (some l) i text'
            (cfg.maxNotices key) (cfg.maxLength key)
            (Notices.notify (some l) i text (cfg.maxNotices key) (cfg.maxLength key) (s.noticesOf cfg key)).1).2⟩] := by
    intro text'
    refine ⟨?_, ?_⟩
    · rw [notify_noticesOf ended₁ key key _ _ writes₁, ite_eq_left rfl, life₁, log₁]
    · rw [notify_notes cfg _ key _ _ writes₁, life₁, log₁]
  obtain ⟨log₂, notes₂⟩ := second text
  rw [again] at log₂ notes₂
  refine ⟨fun other => ?_, ?_, fun text' other => ?_⟩
  · by_cases same : key = other
    · subst same
      rw [log₂, log₁]
    · rw [notify_noticesOf ended₁ key other _ _ writes₁, ite_eq_right same]
  · generalize (⟨key, i, text, some (Notices.notify (some l) i text (cfg.maxNotices key)
        (cfg.maxLength key) (s.noticesOf cfg key)).2⟩ : FlowNotice) = first at notes₁ notes₂
    have both : ((s.notify cfg key i text).notify cfg key i text).notes = s.notes ++ [first, first] := by
      rw [notes₂, notes₁]
      simp
    have atSecond : ((s.notify cfg key i text).notify cfg key i text).notes[s.notes.length + 1]?
        = some first := by
      rw [both]
      simp
    have atFirst : ((s.notify cfg key i text).notify cfg key i text).notes[s.notes.length]?
        = some first := by
      rw [both]
      simp
    rw [outcomeOf_of atSecond, outcomeOf_of atFirst]
  · obtain ⟨log', notes'⟩ := second text'
    have found := Notices.notify_unchanged (congrArg Prod.fst again)
    have reused := Notices.notify_reused (maxNotices := cfg.maxNotices key) found (Ne.symm other)
    rw [reused] at log' notes'
    exact ⟨by rw [log', log₁], notes'⟩

/-! ## Resume -/

/-- Resume: of a task a resume skipped, once the queue reported its end (when the ids `uuid4` made in
the current invocation do not collide), the id of a notice of flow code takes effect in the life the
task's last journal row names (`noticeLife`). A notice whose id that life names, with the text the log
records, adds no row to any log and gets that notice's ticket, of which flow code reads an outcome,
for the log is closed; any other notice is refused, and no notice is sent. -/
theorem Reachable.skipped_notify {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) {r : TaskResult} {a : Nat}
    (ended : QueueEvent.ended r a ∈ s.queue.log) (skipped : r.stop = Stop.skipped) (id : NoticeId)
    (text : String) :
    s.noticeLife cfg r.task.key = (s.lastRows.find? (·.key == r.task.key)).bind (·.life)
      ∧ ((∃ l ticket, s.noticeLife cfg r.task.key = some l
            ∧ Notices.named l id (s.noticesOf cfg r.task.key)
              = some (Notices.recorded text (cfg.maxLength r.task.key), ticket))
          → (∀ other, (s.notify cfg r.task.key id text).noticesOf cfg other = s.noticesOf cfg other)
            ∧ ∃ ticket, (s.notify cfg r.task.key id text).notes = s.notes ++ [⟨r.task.key, id, text, some ticket⟩]
              ∧ (s.notify cfg r.task.key id text).outcomeOf cfg s.notes.length ≠ none)
      ∧ ((¬ ∃ l ticket, s.noticeLife cfg r.task.key = some l
            ∧ Notices.named l id (s.noticesOf cfg r.task.key)
              = some (Notices.recorded text (cfg.maxLength r.task.key), ticket))
          → ∃ reason, (s.notify cfg r.task.key id text).notes
              = s.notes ++ [⟨r.task.key, id, text, some (.error reason)⟩]
            ∧ Notices.notices ((s.notify cfg r.task.key id text).noticesOf cfg r.task.key)
              = Notices.notices (s.noticesOf cfg r.task.key)) := by
  have finished := h.components.queue.endsRecorded.finished r a ended
  have skippedKey : s.skippedKey r.task.key = true := List.any_eq_true.mpr ⟨_, finished, by simp [skipped]⟩
  obtain ⟨closed, written, same, _⟩ := h.ended_notify apart ended id text
  have writes := holds_of_ended ended
  have life : s.noticeLife cfg r.task.key = (s.lastRows.find? (·.key == r.task.key)).bind (·.life) := by
    unfold noticeLife
    simp [skippedKey, closed]
  refine ⟨life, fun ⟨l, ticket, isLife, found⟩ => ?_, fun unfound => ?_⟩
  · have unchanged := Notices.notify_skipped (maxNotices := cfg.maxNotices r.task.key) found rfl
    have notes := notify_notes cfg s r.task.key id text writes
    rw [isLife, unchanged] at notes
    have log : (s.notify cfg r.task.key id text).noticesOf cfg r.task.key = s.noticesOf cfg r.task.key := by
      rw [notify_noticesOf h.logsEnded r.task.key r.task.key id text writes, ite_eq_left rfl, isLife, unchanged]
    refine ⟨fun other => ?_, ticket, notes, ?_⟩
    · by_cases its : r.task.key = other
      · subst its
        exact log
      · rw [notify_noticesOf h.logsEnded r.task.key other id text writes, ite_eq_right its]
    · have atLast : (s.notify cfg r.task.key id text).notes[s.notes.length]?
          = some ⟨r.task.key, id, text, some ticket⟩ := by
        rw [notes]
        simp
      rw [outcomeOf_of atLast]
      show Notices.outcome ((s.notify cfg r.task.key id text).noticesOf cfg r.task.key) ticket ≠ none
      rw [log]
      cases ticket with
      | error reason => simp [Notices.outcome]
      | ok n => exact Notices.outcome_ended (Notices.named_ok found) (.inl closed)
  · rcases written with ⟨reason, _, _, notes⟩ | ⟨kept, l, record, ticket, isLife, found, _⟩
    · exact ⟨reason, notes, same⟩
    · exfalso
      apply unfound
      have log := notify_noticesOf (cfg := cfg) h.logsEnded r.task.key r.task.key id text writes
      rw [ite_eq_left rfl, kept, isLife] at log
      exact ⟨l, _, isLife, Notices.notify_unchanged log.symm⟩

/-- The refusal of a notice flow code sends to a task a resume skipped, once the queue reported its
end, of an id that the life the task's last journal row names does not hold with that text:
`reused` when that life holds a notice of the id, of another text, and `ended` when it holds none,
as the log is closed (`Notices.notify`). -/
theorem Reachable.skipped_refusal {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (here : (ids.map (·.id)).Nodup) {r : TaskResult} {a : Nat}
    (ended : QueueEvent.ended r a ∈ s.queue.log) (id : NoticeId) (text : String)
    (unfound : ¬ ∃ l ticket, s.noticeLife cfg r.task.key = some l
      ∧ Notices.named l id (s.noticesOf cfg r.task.key)
        = some (Notices.recorded text (cfg.maxLength r.task.key), ticket)) :
    (s.notify cfg r.task.key id text).notes = s.notes ++ [⟨r.task.key, id, text, some (.error
      (match (s.noticeLife cfg r.task.key).bind fun l => Notices.named l id (s.noticesOf cfg r.task.key) with
        | some _ => .reused
        | none => .ended))⟩] := by
  have closed := (h.ended_notify here ended id text).1
  rw [notify_notes cfg s r.task.key id text (holds_of_ended ended)]
  unfold Notices.notify
  cases life : s.noticeLife cfg r.task.key with
  | none => simp [Notices.refusal, closed]
  | some l =>
    cases found : Notices.named l id (s.noticesOf cfg r.task.key) with
    | none => simp [found, Notices.refusal, closed]
    | some entry =>
      obtain ⟨record, ticket⟩ := entry
      have other : record ≠ Notices.recorded text (cfg.maxLength r.task.key) := fun same =>
        unfound ⟨l, ticket, life, by rw [found, same]⟩
      simp [found, other]

/-- Across invocations: of a task a resume skipped, the life of its notices log that its last
journal row names, as the invocation began, is the life of the attempt whose result flow code gets:
the current life of the log `N` the run recorded the row from, in an earlier invocation
(`recordAttempt`), which the key's log extends. So the notice each id names in that life, and every
outcome `N` decided, stay in the current invocation, when the ids `uuid4` made in the earlier
invocations did not collide. -/
theorem Invocations.skipped_life {cfg : PipelineConfig}
    {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState}
    (chain : Invocations cfg done began) (apart : ∀ inv ∈ done, (inv.2.1.map (·.id)).Nodup)
    {ids : List Task} {s : PipelineState} (h : Reachable cfg began ids s) {result : TaskResult}
    (finished : QueueEvent.finished result ∈ s.queue.log) (skipped : result.stop = Stop.skipped) :
    ∃ row N rest, s.lastRows.find? (·.key == result.task.key) = some row
      ∧ row ∈ journalRows cfg.format began.journal
      ∧ (∃ r attempt filledAfter filledFile, r.task.key = result.task.key
          ∧ row = recordAttempt r attempt filledAfter filledFile N)
      ∧ row.life = some (Notices.life N)
      ∧ s.noticesOf cfg result.task.key = N ++ rest
      ∧ (∀ i entry, Notices.named (Notices.life N) i N = some entry →
          Notices.named (Notices.life N) i (s.noticesOf cfg result.task.key) = some entry)
      ∧ ∀ (ticket : NoticeTicket) (o : NoticeOutcome),
          (∀ n, ticket = .ok n → ∃ l answers, (Notices.notices N)[n]? = some ⟨.flow, l, answers⟩) →
          Notices.outcome N ticket = some o → Notices.outcome (s.noticesOf cfg result.task.key) ticket = some o := by
  obtain ⟨_, _, row, N, rest, found, read, recorded, notices, _, _, _⟩ :=
    chain.skipped_handed_recorded apart h finished skipped
  obtain ⟨r, attempt, filledAfter, filledFile, key, is⟩ := recorded
  have grows : N <+: s.noticesOf cfg result.task.key := by rw [notices]; exact List.prefix_append _ _
  refine ⟨row, N, rest, found, read, ⟨r, attempt, filledAfter, filledFile, key, is⟩, by rw [is]; rfl, notices,
    fun i entry named => Notices.named_prefix grows named, fun ticket o flow decided => ?_⟩
  exact (h.components.notices result.task.key).outcome_final grows flow decided

/-! ## Failure paths -/

/-- A notice whose append fails changes nothing: no row, no notice for flow code to await, and its id
takes no effect, so a later send of it is a first send. -/
theorem notifyFailed_first (cfg : PipelineConfig) (s : PipelineState) (key : Key) (id : NoticeId)
    (text : String) : s.notifyFailed = s ∧ s.notifyFailed.notify cfg key id text = s.notify cfg key id text :=
  ⟨rfl, rfl⟩

/-- A resume drops every notice of `notes`; flow code read no outcome of a notice the run held, in
that state or in any state whose decisions it kept. -/
theorem held_unread {cfg : PipelineConfig} {s t : PipelineState} (kept : NotesKept cfg s t) {i : Nat}
    {note : FlowNotice} (held : t.notes[i]? = some note) (none_ : note.ticket = none) (env : PipelineEnv)
    (appending : Option TaskResult) {taken : Bool} :
    s.outcomeOf cfg i = none ∧ t.outcomeOf cfg i = none ∧ (t.resume cfg env appending taken).notes = [] := by
  refine ⟨?_, by rw [outcomeOf_of held, none_]; rfl, rfl⟩
  cases was : s.notes[i]? with
  | none => unfold outcomeOf; rw [was]
  | some old =>
    rw [outcomeOf_of was]
    cases ticket : old.ticket with
    | none => rfl
    | some tk =>
      obtain ⟨now, at_, _, _, _, same⟩ := kept.2 i old was
      rw [held] at at_
      have nowIs : note = now := Option.some.inj at_
      subst nowIs
      rw [same tk ticket] at none_
      cases none_

/-! ## Wake-ups -/

/-- The run's handling of an event of the queue changes `notes` only at a `start`, an `ended` or a
`deferred` event, where it places the notices it holds. -/
theorem handle_notes_quiet (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (event : QueueEvent)
    (noStart : ∀ task a running slots, event ≠ .start task a running slots) (noEnd : ∀ r a, event ≠ .ended r a)
    (noDeferral : ∀ task c, event ≠ .deferred task c) : (handle cfg env s event).notes = s.notes := by
  cases event with
  | start task a running slots => exact absurd rfl (noStart task a running slots)
  | ended r a => exact absurd rfl (noEnd r a)
  | deferred task c => exact absurd rfl (noDeferral task c)
  | asked task number =>
    show (s.wakeAnswered cfg task.key number).notes = s.notes
    rw [wakeAnswered_shape]
  | queued => rfl
  | result => rfl
  | finished => rfl
  | continued => rfl
  | duplicateKeyRefused => rfl
  | retry => rfl
  | throttle => rfl

/-- Wake-ups: between a state where flow code reads no outcome of its `i`-th notice and a later
state that keeps what it decided and gives one, either the notice had no ticket before, and a step
that gives tickets gave it one (`notify`, or the run's `place` at a `start`, an `ended` or a
`deferred` event, `handle_notes_quiet`), or its key's log gained a row that hands its number (a take,
a round of `ask`), a `closed` row or a `reopened` row (the end or the deferral of a task, a cancel of
a running task, a new life). -/
theorem Reachable.outcome_wakes {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s t : PipelineState} (ht : Reachable cfg began ids t) (kept : NotesKept cfg s t)
    {i : Nat} (undecided : s.outcomeOf cfg i = none) {o : NoticeOutcome} (decided : t.outcomeOf cfg i = some o) :
    ∃ note, t.notes[i]? = some note
      ∧ ((∀ old, s.notes[i]? = some old → old.ticket = none)
        ∨ ∃ n added, note.ticket = some (.ok n) ∧ t.noticesOf cfg note.key = s.noticesOf cfg note.key ++ added
            ∧ ∃ row ∈ added, Notices.handsNotice n row = true ∨ row = .closed ∨ row = .reopened) := by
  cases held : t.notes[i]? with
  | none => unfold outcomeOf at decided; rw [held] at decided; cases decided
  | some note =>
    refine ⟨note, rfl, ?_⟩
    cases was : s.notes[i]? with
    | none => exact .inl fun old is => nomatch is
    | some old =>
      cases ticket : old.ticket with
      | none =>
        refine .inl fun old' is => ?_
        have : old = old' := Option.some.inj is
        subst this
        exact ticket
      | some tk =>
        right
        obtain ⟨now, at_, key, _, _, same⟩ := kept.2 i old was
        rw [held] at at_
        have nowIs : note = now := Option.some.inj at_
        subst nowIs
        have tkNow := same tk ticket
        rw [outcomeOf_of was, ticket] at undecided
        rw [outcomeOf_of held, tkNow] at decided
        obtain ⟨added, grew⟩ := kept.1 note.key
        have reached := ht.components.notices note.key
        rw [← grew] at reached
        have undecided' : Notices.outcome (s.noticesOf cfg note.key) tk = none := by rw [key]; exact undecided
        have decided' : Notices.outcome (s.noticesOf cfg note.key ++ added) tk = some o := by rw [grew]; exact decided
        obtain ⟨n, isN, row, mem, which⟩ := reached.outcome_decided undecided' decided'
        exact ⟨n, added, by rw [tkNow, isN], grew.symm, row, mem, which⟩

end PipelineState

/-- info: 'Contraagent.PipelineState.Reachable.notices_once' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.notices_once

/-- info: 'Contraagent.PipelineState.Reachable.ticketsSent' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.ticketsSent

/-- info: 'Contraagent.PipelineState.Reachable.steps_kept' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.steps_kept

/-- info: 'Contraagent.PipelineState.Reachable.outcome_kept' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.outcome_kept

/-- info: 'Contraagent.PipelineState.Reachable.resume_logs' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.resume_logs

/-- info: 'Contraagent.PipelineState.Reachable.outcome_truthful' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.outcome_truthful

/-- info: 'Contraagent.PipelineState.outcomeOf_refused' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.outcomeOf_refused

/-- info: 'Contraagent.PipelineState.Reachable.untaken_unhanded' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.untaken_unhanded

/-- info: 'Contraagent.PipelineState.Reachable.ended_decided' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.ended_decided

/-- info: 'Contraagent.PipelineState.Reachable.unticketed' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.unticketed

/-- info: 'Contraagent.PipelineState.Reachable.held_first' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.held_first

/-- info: 'Contraagent.PipelineState.notify_held_rows' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.notify_held_rows

/-- info: 'Contraagent.PipelineState.Reachable.start_open' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.start_open

/-- info: 'Contraagent.PipelineState.Reachable.start_writes' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.start_writes

/-- info: 'Contraagent.PipelineState.Reachable.start_failed' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.start_failed

/-- info: 'Contraagent.PipelineState.ended_failed' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.ended_failed

/-- info: 'Contraagent.PipelineState.Reachable.started_placed' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.started_placed

/-- info: 'Contraagent.PipelineState.Reachable.notify_repeat' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.notify_repeat

/-- info: 'Contraagent.PipelineState.Reachable.skipped_notify' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.skipped_notify

/-- info: 'Contraagent.PipelineState.Invocations.skipped_life' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Invocations.skipped_life

/-- info: 'Contraagent.PipelineState.notifyFailed_first' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.notifyFailed_first

/-- info: 'Contraagent.PipelineState.held_unread' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.held_unread

/-- info: 'Contraagent.PipelineState.Reachable.outcome_wakes' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.outcome_wakes

/-- info: 'Contraagent.PipelineState.handle_notes_quiet' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.handle_notes_quiet

end Contraagent
