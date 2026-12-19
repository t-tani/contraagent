import Contraagent.Pipeline.Pipeline.Unfinished
import Contraagent.Dispatch.Queue.Ended

/-!
# A marker stays until a row of its key follows it

An attempt that the end of an invocation cut left its task's in-flight marker, which holds the
rows the journal read as the attempt started, and no row of the key after them. Each later
invocation keeps the marker, or a marker of the same key at a later place, until a row of the key
follows it: a resume keeps the marker of every key it names as cut (`_clear_inflight`); a start
of the task writes it anew at the rows the journal reads then, which are no fewer; a deferral
leaves it (`unmarkDeferred`); and the task's end, which removes it, follows the `result` event of
its attempt (`Reachable.endsRecorded` of the queue), whose row the run appended, or could not
write, and then the end leaves the marker (`unmarkEnded`): only a task a resume skipped ends with
no result, and a resume does not skip a key it names as cut. A resume reads every row it read
before at the same place, for the one before it ended the journal's line with no end
(`Log.endLine_appends`), so the places the markers hold keep their meaning. The rows a journal
reads once its line with no end is ended only grow, whether an append is cut or not
(`journalRows_endLine_append`), and the next resume reads them first.

So, of every marker an earlier invocation left as it ended, each later invocation begins with a
journal that holds a row of the marker's key from the marker's place on, or with the key named
as cut and a marker of it kept at that place or later, or with no row of the key at all, when
the marker did not read (`Invocations.pending`). A result whose row could not be written, of a
task with a marker, leaves a marker of its key at that marker's place or later for the rest of
its invocation (`Invocations.failed_marked`). A task that the queue of an invocation skips is of
a key that the resume did not name as cut and that has a row; so of every marker of its key that
any earlier invocation left, of every attempt of it that ran as an earlier invocation ended, its
life begun or its kind one that emits no rows, and of every attempt of it whose row could not be
written in an earlier invocation, the journal the
invocation read holds a row of the key after the marker's place (`Invocations.skipped_followed`):
the row the skip goes by is of an attempt that started after every attempt of the task that an
end cut, and after every attempt of it whose row could not be written.
-/

namespace Contraagent

namespace PipelineState

/-- Whether the journal holds a row of `key` from the place `place` on: an attempt of the key
that started at `place` finished. -/
def Followed (format : RowFormat JournalRow) (journal : Log) (key : Key) (place : Nat) : Prop :=
  ∃ row ∈ (journalRows format journal).drop place, row.key = key

theorem followed_mono {rows : List JournalRow} {key : Key} {p q : Nat} (le : p ≤ q)
    (followed : ∃ row ∈ rows.drop q, row.key = key) : ∃ row ∈ rows.drop p, row.key = key := by
  obtain ⟨row, held, its⟩ := followed
  have later : rows.drop q = (rows.drop p).drop (q - p) := by
    rw [List.drop_drop]
    congr 1
    omega
  rw [later] at held
  exact ⟨row, List.mem_of_mem_drop held, its⟩

theorem followed_append {rows : List JournalRow} (more : List JournalRow) {key : Key} {place : Nat}
    (followed : ∃ row ∈ rows.drop place, row.key = key) : ∃ row ∈ (rows ++ more).drop place, row.key = key := by
  obtain ⟨row, held, its⟩ := followed
  by_cases le : place ≤ rows.length
  · rw [List.drop_append_of_le_length le]
    exact ⟨row, List.mem_append_left _ held, its⟩
  · rw [List.drop_eq_nil_of_le (by omega)] at held
    cases held

theorem followed_new {rows more : List JournalRow} {place : Nat} (le : place ≤ rows.length) {row : JournalRow}
    (held : row ∈ more) : ∃ other ∈ (rows ++ more).drop place, other.key = row.key := by
  rw [List.drop_append_of_le_length le]
  exact ⟨row, List.mem_append_right _ held, rfl⟩

/-! ## Every end of a key the resume named as cut follows a result -/

/-- Of a log, the latest event first: every `ended` event of a key of `U` follows a `result`
event of its key. -/
def EndedRecorded (U : List Key) : List QueueEvent → Prop
  | [] => True
  | .ended r _ :: rest =>
    (U.contains r.task.key = true → ∃ r' a, QueueEvent.result r' a ∈ rest ∧ r'.task.key = r.task.key)
      ∧ EndedRecorded U rest
  | _ :: rest => EndedRecorded U rest

theorem EndedRecorded.suffix {U : List Key} : ∀ {log : List QueueEvent}, EndedRecorded U log →
    ∀ {part : List QueueEvent}, part <:+ log → EndedRecorded U part
  | [], _, part, below => by rw [List.suffix_nil.mp below]; trivial
  | event :: rest, h, part, below => by
    rcases List.suffix_cons_iff.mp below with same | lower
    · rw [same]; exact h
    · have tail : EndedRecorded U rest := by cases event <;> first | exact h.2 | exact h
      exact tail.suffix lower

/-- A log whose ends follow their results, but those of skipped results, none of which is of a
key of `U`. -/
theorem endedRecorded_of (U : List Key) : ∀ (log : List QueueEvent), ResultFirst log →
    (∀ r a, QueueEvent.ended r a ∈ log → r.stop = Stop.skipped → U.contains r.task.key = false) →
    EndedRecorded U log
  | [], _, _ => trivial
  | event :: rest, first, skips => by
    have later : ∀ r a, QueueEvent.ended r a ∈ rest → r.stop = Stop.skipped → U.contains r.task.key = false :=
      fun r a mem => skips r a (List.mem_cons_of_mem _ mem)
    cases event with
    | ended r a =>
      refine ⟨fun cut => ?_, endedRecorded_of U rest first.2 later⟩
      rcases first.1 with skipped | ⟨a', logged⟩
      · rw [skips r a List.mem_cons_self skipped] at cut
        cases cut
      · exact ⟨r, a', logged, rfl⟩
    | _ => exact endedRecorded_of U rest first later

/-- In every state a run reaches, every `ended` event of a key whose attempt the end of the
previous invocation cut follows a `result` event of its key: the queue reports a task's end
after its result, but for a task a resume skipped (`Reachable.endsRecorded`), and the resume's
skip does not accept a key it named as cut. -/
theorem Reachable.endedRecorded {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) : EndedRecorded s.unfinished s.queue.log := by
  have ends := h.components.queue.endsRecorded
  refine endedRecorded_of _ _ ends.first fun r a told skipped => ?_
  obtain ⟨env, skips⟩ := h.skipped_accepted (ends.finished r a told) skipped
  obtain ⟨_, _, uncut, _⟩ := queueEnv_skip_row s env r.task skips
  exact uncut

/-! ## The markers earlier invocations left, within an invocation -/

/-- What holds of the markers `M` that earlier invocations left, in an invocation whose resume
read `U` as the keys whose attempts the end cut, given the events of the queue the run handled
(`seen`), the journal's log, the markers and the results whose row could not be written. Each
marker's place is no later than the rows the journal reads. Once a result of its key was
handled, the journal, once its line with no end is ended, holds a row of the key from that place
on, or the row of a result of the key could not be written. And the journal does; or the key is
of `U` and the markers hold one of the key at that place or later; or the journal holds no row
of the key. -/
def PendingCore (format : RowFormat JournalRow) (U : List Key) (M : List (Key × Nat)) (seen : List QueueEvent)
    (journal : Log) (inflight : List (Key × Nat)) (failed : List (Key × Option Nat)) : Prop :=
  ∀ m ∈ M, m.2 ≤ (journalRows format journal).length
    ∧ ((∃ r a, QueueEvent.result r a ∈ seen ∧ r.task.key = m.1) →
        Followed format journal.endLine m.1 m.2 ∨ failed.any (·.1 == m.1) = true)
    ∧ (Followed format journal.endLine m.1 m.2
        ∨ (U.contains m.1 = true ∧ ∃ p, (m.1, p) ∈ inflight ∧ m.2 ≤ p)
        ∨ ∀ row ∈ journalRows format journal.endLine, row.key ≠ m.1)

/-- An event that tells of no result keeps `PendingCore` of the journal, the markers and the
results whose row could not be written that it leaves as they are. -/
theorem PendingCore.quiet {format : RowFormat JournalRow} {U : List Key} {M : List (Key × Nat)} {seen : List QueueEvent}
    {journal : Log} {inflight : List (Key × Nat)} {failed : List (Key × Option Nat)}
    (h : PendingCore format U M seen journal inflight failed)
    (event : QueueEvent) (other : event.records = false) : PendingCore format U M (event :: seen) journal inflight failed := by
  intro m held
  obtain ⟨le, results, now⟩ := h m held
  refine ⟨le, fun ⟨r, a, told, key⟩ => results ⟨r, a, ?_, key⟩, now⟩
  rcases List.mem_cons.mp told with here | old
  · rw [← here] at other; cases other
  · exact old

/-- `PendingCore` for every log that holds what the run handled, whose ends of keys of `U`
follow their results. -/
def PendingKept (format : RowFormat JournalRow) (U : List Key) (M : List (Key × Nat)) (seen : List QueueEvent)
    (journal : Log) (inflight : List (Key × Nat)) (failed : List (Key × Option Nat)) : Prop :=
  ∀ L, seen <:+ L → EndedRecorded U L → PendingCore format U M seen journal inflight failed

theorem pendingKept_keeps (cfg : PipelineConfig) (U : List Key) (M : List (Key × Nat)) :
    FilesKeep cfg U fun seen journal inflight failed _ => PendingKept cfg.format U M seen journal inflight failed := by
  intro env s event seen u kept
  have before : ∀ L, event :: seen <:+ L → EndedRecorded U L →
      PendingCore cfg.format U M seen s.journal s.inflight s.failed :=
    fun L within ends => kept L ((List.suffix_cons _ _).trans within) ends
  cases event with
  | start task attempt running slots =>
    obtain ⟨journal, failed, _, started⟩ := handle_start cfg env s task attempt running slots
    rw [journal, failed]
    rcases started with ⟨inflight, _⟩ | ⟨inflight, _⟩ <;> rw [inflight]
    · refine fun L within ends m held => ?_
      obtain ⟨le, results, now⟩ := (before L within ends).quiet (.start task attempt running slots) rfl m held
      refine ⟨le, results, now.imp_right (Or.imp_left fun ⟨cut, p, marked, at_⟩ => ⟨cut, ?_⟩)⟩
      by_cases same : task.key = m.1
      · rw [← same]
        exact ⟨_, List.mem_cons_self, le⟩
      · exact ⟨p, List.mem_cons_of_mem _ (List.mem_filter.mpr ⟨marked, by simpa using fun eq => same eq.symm⟩), at_⟩
    · exact fun L within ends => (before L within ends).quiet (.start task attempt running slots) rfl
  | result r attempt =>
    obtain ⟨journal, inflight, failed⟩ := handle_result cfg env s r attempt
    rw [journal, inflight, failed]
    have rows := journalRows_endLine_append cfg.format s.journal (s.rowOf cfg env r) env.written
    have grew := (journalRows_append_prefix cfg.format s.journal (s.rowOf cfg env r) env.written).length_le
    have endedLe := (journalRows_endLine_prefix cfg.format s.journal).length_le
    have its : (s.rowOf cfg env r).key = r.task.key := rfl
    have more : ∀ key, s.failed.any (·.1 == key) = true →
        (if (s.journal.data [cfg.format.render (s.rowOf cfg env r)]).length ≤ env.written then s.failed
          else s.failedWith r.task.key).any (·.1 == key) = true := by
      intro key had
      split
      · exact had
      · simp only [failedWith, List.any_cons, had, Bool.or_true]
    refine fun L within ends m held => ?_
    obtain ⟨le, results, now⟩ := before L within ends m held
    unfold Followed
    rw [rows]
    -- The row reaches the journal once its line is ended, or its append raised.
    have this_row : r.task.key = m.1 →
        (∃ row ∈ (journalRows cfg.format s.journal.endLine
          ++ reachedRow cfg.format s.journal (s.rowOf cfg env r) env.written).drop m.2, row.key = m.1)
        ∨ (if (s.journal.data [cfg.format.render (s.rowOf cfg env r)]).length ≤ env.written then s.failed
          else s.failedWith r.task.key).any (·.1 == m.1) = true := by
      intro same
      unfold reachedRow
      split
      · left
        rw [← same, ← its]
        exact followed_new (Nat.le_trans le endedLe) List.mem_cons_self
      · rename_i short
        right
        have notWhole : ¬ (s.journal.data [cfg.format.render (s.rowOf cfg env r)]).length ≤ env.written := by omega
        simp only [notWhole, ↓reduceIte, failedWith, List.any_cons, same, beq_self_eq_true, Bool.true_or]
    refine ⟨Nat.le_trans le grew, fun ⟨r', a, told, key⟩ => ?_, ?_⟩
    · rcases List.mem_cons.mp told with here | old
      · cases here
        exact this_row key
      · rcases results ⟨r', a, old, key⟩ with followed | had
        · exact .inl (followed_append _ followed)
        · exact .inr (more _ had)
    · rcases now with followed | marked | none
      · exact .inl (followed_append _ followed)
      · exact .inr (.inl marked)
      · unfold reachedRow
        split
        · by_cases same : r.task.key = m.1
          · left
            rw [← same, ← its]
            exact followed_new (Nat.le_trans le endedLe) List.mem_cons_self
          · refine .inr (.inr fun row held' => ?_)
            rcases List.mem_append.mp held' with old | new
            · exact none row old
            · simp only [List.mem_singleton] at new
              rw [new, its]
              exact same
        · refine .inr (.inr fun row held' => ?_)
          rw [List.append_nil] at held'
          exact none row held'
  | ended r attempt =>
    obtain ⟨journal, inflight, failed⟩ := handle_ended cfg env s r attempt
    rw [journal, inflight, failed]
    refine fun L within ends m held => ?_
    obtain ⟨le, results, now⟩ := (before L within ends).quiet (.ended r attempt) rfl m held
    refine ⟨le, results, ?_⟩
    rcases now with followed | ⟨cut, p, marked, at_⟩ | none
    · exact .inl followed
    · by_cases same : r.task.key = m.1
      · have recorded := (ends.suffix within).1 (by rw [same]; exact cut)
        obtain ⟨r', a, told, key⟩ := recorded
        rcases (before L within ends m held).2.1 ⟨r', a, told, key.trans same⟩ with followed | had
        · exact .inl followed
        · refine .inr (.inl ⟨cut, p, ?_, at_⟩)
          rw [same, had]
          exact marked
      · refine .inr (.inl ⟨cut, p, ?_, at_⟩)
        split
        · exact marked
        · exact List.mem_filter.mpr ⟨marked, by simpa using fun eq => same eq.symm⟩
    · exact .inr (.inr none)
  | deferred task cause =>
    obtain ⟨journal, inflight, failed⟩ := handle_deferred cfg env s task cause
    rw [journal, inflight, failed]
    refine fun L within ends m held => ?_
    obtain ⟨le, results, now⟩ := (before L within ends).quiet (.deferred task cause) rfl m held
    refine ⟨le, results, now.imp_right (Or.imp_left fun ⟨cut, p, marked, at_⟩ => ⟨cut, p, ?_, at_⟩)⟩
    split
    · exact marked
    · rename_i notKept
      refine List.mem_filter.mpr ⟨marked, ?_⟩
      simp only [bne_iff_ne, ne_eq]
      intro same
      rw [u, ← same] at notKept
      simp only [Bool.or_eq_true, not_or] at notKept
      exact notKept.1 cut
  | queued task => exact fun L within ends => (before L within ends).quiet (.queued task) rfl
  | duplicateKeyRefused task => exact fun L within ends => (before L within ends).quiet (.duplicateKeyRefused task) rfl
  | retry task stop waitS => exact fun L within ends => (before L within ends).quiet (.retry task stop waitS) rfl
  | throttle task slots => exact fun L within ends => (before L within ends).quiet (.throttle task slots) rfl
  | finished r => exact fun L within ends => (before L within ends).quiet (.finished r) rfl
  | continued task attempt running slots =>
    exact fun L within ends => (before L within ends).quiet (.continued task attempt running slots) rfl
  | asked task number =>
    rw [handle_asked]
    exact fun L within ends => (before L within ends).quiet (.asked task number) rfl

/-- In every state an invocation reaches, of the markers `M` that earlier invocations left:
what `PendingCore` says, when it held as the invocation began. -/
theorem Reachable.pending {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) {M : List (Key × Nat)}
    (start : PendingCore cfg.format began.unfinished M [] began.journal began.inflight began.failed) :
    PendingCore cfg.format began.unfinished M s.queue.log s.journal s.inflight s.failed := by
  have kept := h.files (pendingKept_keeps cfg began.unfinished M) fun _ _ _ => start
  have ends := h.endedRecorded
  rw [h.unfinished_began] at ends
  exact kept s.queue.log (List.suffix_refl _) ends

/-- The places the markers hold are no later than the rows the journal reads; and each result
whose row could not be written of a key that had a marker then leaves a marker of its key at that
place or later. -/
def MarkersKept (format : RowFormat JournalRow) (journal : Log) (inflight : List (Key × Nat))
    (failed : List (Key × Option Nat)) : Prop :=
  (∀ m ∈ inflight, m.2 ≤ (journalRows format journal).length)
    ∧ ∀ key p, (key, some p) ∈ failed → ∃ q, (key, q) ∈ inflight ∧ p ≤ q

theorem mem_of_lookup {entries : List (Key × Nat)} {key : Key} {p : Nat} (found : entries.lookup key = some p) :
    (key, p) ∈ entries := by
  obtain ⟨l₁, l₂, is, _⟩ := List.lookup_eq_some_iff.mp found
  rw [is]
  exact List.mem_append_right _ List.mem_cons_self

theorem markersKept_keeps (cfg : PipelineConfig) (U : List Key) :
    FilesKeep cfg U fun _ journal inflight failed _ => MarkersKept cfg.format journal inflight failed := by
  intro env s event seen _ ⟨below, marked⟩
  cases event with
  | start task attempt running slots =>
    obtain ⟨journal, failed, _, started⟩ := handle_start cfg env s task attempt running slots
    rw [journal, failed]
    rcases started with ⟨inflight, _⟩ | ⟨inflight, _⟩ <;> rw [inflight]
    · refine ⟨fun m held => ?_, fun key p held => ?_⟩
      · rcases List.mem_cons.mp held with rfl | old
        · exact Nat.le_refl _
        · exact below m (List.mem_filter.mp old).1
      · obtain ⟨q, kept, le⟩ := marked key p held
        by_cases same : task.key = key
        · subst same
          exact ⟨_, List.mem_cons_self, Nat.le_trans le (below _ kept)⟩
        · exact ⟨q, List.mem_cons_of_mem _ (List.mem_filter.mpr ⟨kept, by simpa using fun eq => same eq.symm⟩), le⟩
    · exact ⟨below, marked⟩
  | result r attempt =>
    obtain ⟨journal, inflight, failed⟩ := handle_result cfg env s r attempt
    rw [journal, inflight, failed]
    have grew := (journalRows_append_prefix cfg.format s.journal (s.rowOf cfg env r) env.written).length_le
    refine ⟨fun m held => Nat.le_trans (below m held) grew, fun key p held => ?_⟩
    split at held
    · exact marked key p held
    · rcases List.mem_cons.mp held with new | old
      · simp only [Prod.mk.injEq] at new
        obtain ⟨rfl, found⟩ := new
        exact ⟨p, mem_of_lookup found.symm, Nat.le_refl _⟩
      · exact marked key p old
  | ended r attempt =>
    obtain ⟨journal, inflight, failed⟩ := handle_ended cfg env s r attempt
    rw [journal, inflight, failed]
    refine ⟨fun m held => ?_, fun key p held => ?_⟩
    · split at held
      · exact below m held
      · exact below m (List.mem_filter.mp held).1
    · obtain ⟨q, kept, le⟩ := marked key p held
      refine ⟨q, ?_, le⟩
      split
      · exact kept
      · rename_i notFailed
        refine List.mem_filter.mpr ⟨kept, ?_⟩
        simp only [bne_iff_ne, ne_eq]
        intro same
        rw [← same] at notFailed
        exact notFailed (List.any_eq_true.mpr ⟨(key, some p), held, by simp⟩)
  | deferred task cause =>
    obtain ⟨journal, inflight, failed⟩ := handle_deferred cfg env s task cause
    rw [journal, inflight, failed]
    refine ⟨fun m held => ?_, fun key p held => ?_⟩
    · split at held
      · exact below m held
      · exact below m (List.mem_filter.mp held).1
    · obtain ⟨q, kept, le⟩ := marked key p held
      refine ⟨q, ?_, le⟩
      split
      · exact kept
      · rename_i notKept
        refine List.mem_filter.mpr ⟨kept, ?_⟩
        simp only [bne_iff_ne, ne_eq]
        intro same
        rw [← same] at notKept
        exact notKept (by rw [Bool.or_eq_true]; exact .inr (List.any_eq_true.mpr ⟨(key, some p), held, by simp⟩))
  | asked task number => rw [handle_asked]; exact ⟨below, marked⟩
  | _ => exact ⟨below, marked⟩

theorem Reachable.markersKept {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s)
    (start : ∀ m ∈ began.inflight, m.2 ≤ (journalRows cfg.format began.journal).length) :
    MarkersKept cfg.format s.journal s.inflight s.failed :=
  h.files (markersKept_keeps cfg began.unfinished) ⟨start, fun _ _ held => by rw [h.began_failed] at held; cases held⟩

theorem Reachable.markersBelow {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s)
    (start : ∀ m ∈ began.inflight, m.2 ≤ (journalRows cfg.format began.journal).length) :
    ∀ m ∈ s.inflight, m.2 ≤ (journalRows cfg.format s.journal).length :=
  (h.markersKept start).1

/-! ## Across invocations -/

/-- A marker as the invocation ended left it, as the resume that followed read it: the resume
names its key as cut and keeps it, or the journal the resume read holds a row of its key from its
place on, or no row of its key at all. -/
theorem resume_marker (cfg : PipelineConfig) (env : PipelineEnv) (appending : Option TaskResult) {taken : Bool} (s : PipelineState)
    {m : Key × Nat} (held : m ∈ s.inflight) :
    ((s.resume cfg env appending taken).unfinished.contains m.1 = true ∧ m ∈ (s.resume cfg env appending taken).inflight)
      ∨ Followed cfg.format (s.resume cfg env appending taken).journal m.1 m.2
      ∨ ∀ row ∈ journalRows cfg.format (s.resume cfg env appending taken).journal, row.key ≠ m.1 := by
  by_cases cut : (s.resume cfg env appending taken).unfinished.contains m.1 = true
  · exact .inl ⟨cut, List.mem_filter.mpr ⟨held, cut⟩⟩
  · right
    have notListed : m.1 ∉ unfinishedKeys (journalRows cfg.format (s.resume cfg env appending taken).journal)
        (markersRead env (journalRows cfg.format (s.resume cfg env appending taken).journal) s.inflight) :=
      fun listed => cut (List.contains_iff_mem.mpr listed)
    by_cases unread : env.markerUnread m.1 = true
    · by_cases has : (journalRows cfg.format (s.resume cfg env appending taken).journal).any (·.key == m.1) = true
      · refine absurd (unfinishedKeys_after_every_row _ _ _ ?_) notListed
        exact mem_markersRead.mpr ⟨m, held, by simp [readMarker, unread, has]⟩
      · exact .inr fun row held' same => has (List.any_eq_true.mpr ⟨row, held', by simp [same]⟩)
    · left
      have read : m ∈ markersRead env (journalRows cfg.format (s.resume cfg env appending taken).journal) s.inflight :=
        mem_markersRead.mpr ⟨m, held, by simp [readMarker, unread]⟩
      cases followed : ((journalRows cfg.format (s.resume cfg env appending taken).journal).drop m.2).any (·.key == m.1) with
      | false => exact absurd (List.mem_map.mpr ⟨m, List.mem_filter.mpr ⟨read, by simp [followed]⟩, rfl⟩) notListed
      | true =>
        obtain ⟨row, at_, its⟩ := List.any_eq_true.mp followed
        exact ⟨row, at_, by simpa using its⟩

/-- The markers the invocations before the current one left, each as it ended. -/
def leftMarkers (done : List (PipelineState × List Task × PipelineState)) : List (Key × Nat) :=
  done.flatMap fun inv => inv.2.2.inflight

/-- As every invocation of a run begins: of every marker an earlier invocation left as it ended,
what `PendingCore` says; and the places of the markers are no later than the rows the journal
reads. -/
theorem Invocations.pending {cfg : PipelineConfig} {done : List (PipelineState × List Task × PipelineState)}
    {began : PipelineState} (chain : Invocations cfg done began) :
    PendingCore cfg.format began.unfinished (leftMarkers done) [] began.journal began.inflight began.failed
      ∧ ∀ m ∈ began.inflight, m.2 ≤ (journalRows cfg.format began.journal).length := by
  induction chain with
  | first => exact ⟨(fun _ mem => nomatch mem), (fun _ mem => nomatch mem)⟩
  | @resumed earlier began₀ ids₀ ended taken env appending _ reached _ _ ih =>
    obtain ⟨pending₀, below₀⟩ := ih
    have pending := reached.pending pending₀
    have below := reached.markersBelow below₀
    have rows := resume_rows cfg env ended appending (taken := taken)
    have endedLe := (journalRows_endLine_prefix cfg.format ended.journal).length_le
    have grown : (journalRows cfg.format ended.journal).length
        ≤ (journalRows cfg.format (ended.resume cfg env appending taken).journal).length := by
      rw [rows, List.length_append, List.length_append]; omega
    have endedJ : (ended.resume cfg env appending taken).journal.endLine = (ended.resume cfg env appending taken).journal :=
      Log.endLine_ended (Log.changeRows_ended _ _ (Log.endLine_tail _) _)
    -- What the resume reads of a marker the invocation left, at its place or before it.
    have stored : ∀ {key : Key} {place p : Nat}, (key, p) ∈ ended.inflight → place ≤ p →
        Followed cfg.format (ended.resume cfg env appending taken).journal key place
          ∨ ((ended.resume cfg env appending taken).unfinished.contains key = true
              ∧ ∃ q, (key, q) ∈ (ended.resume cfg env appending taken).inflight ∧ place ≤ q)
          ∨ ∀ row ∈ journalRows cfg.format (ended.resume cfg env appending taken).journal, row.key ≠ key := by
      intro key place p held le
      rcases resume_marker cfg env appending (taken := taken) ended held with ⟨cut, kept⟩ | followed | none
      · exact .inr (.inl ⟨cut, p, kept, le⟩)
      · exact .inl (followed_mono le followed)
      · exact .inr (.inr none)
    refine ⟨fun m held => ?_, fun m held => ?_⟩
    · have noResult : ¬ ∃ r a, QueueEvent.result r a ∈ ([] : List QueueEvent) ∧ r.task.key = m.1 :=
        fun ⟨_, _, told, _⟩ => nomatch told
      rw [endedJ]
      simp only [leftMarkers, List.flatMap_cons, List.mem_append] at held
      rcases held with left | older
      · exact ⟨Nat.le_trans (below m left) grown, fun no => absurd no noResult, stored left (Nat.le_refl _)⟩
      · obtain ⟨le, _, now⟩ := pending m older
        refine ⟨Nat.le_trans le grown, fun no => absurd no noResult, ?_⟩
        rcases now with followed | ⟨_, p, marked, at_⟩ | none
        · unfold Followed at followed ⊢
          rw [rows]
          exact .inl (followed_append _ (followed_append _ followed))
        · exact stored marked at_
        · unfold Followed
          rw [rows]
          by_cases added : ∃ row ∈ appendedRows cfg env ended appending, row.key = m.1
          · obtain ⟨row, new, its⟩ := added
            exact .inl (its ▸ followed_append _ (followed_new (Nat.le_trans le endedLe) new))
          · by_cases recorded : ∃ row ∈ (ended.cutsOf cfg env appending taken).map (ended.cutRowOf cfg env), row.key = m.1
            · obtain ⟨row, new, its⟩ := recorded
              have within : m.2 ≤ (journalRows cfg.format ended.journal.endLine ++ appendedRows cfg env ended appending).length := by
                rw [List.length_append]; have := Nat.le_trans le endedLe; omega
              exact .inl (its ▸ followed_new within new)
            · refine .inr (.inr fun row held' same => ?_)
              rcases List.mem_append.mp held' with held' | cutMem
              · rcases List.mem_append.mp held' with old | new
                · exact none row old same
                · exact added ⟨row, new, same⟩
              · exact recorded ⟨row, cutMem, same⟩
    · have old := (List.mem_filter.mp held).1
      exact Nat.le_trans (below m old) grown

/-- As every invocation before the current one began, the places of the markers were no later
than the rows the journal read. -/
theorem Invocations.began_below {cfg : PipelineConfig} {done : List (PipelineState × List Task × PipelineState)}
    {began : PipelineState} (chain : Invocations cfg done began) :
    ∀ inv ∈ done, ∀ m ∈ inv.1.inflight, m.2 ≤ (journalRows cfg.format inv.1.journal).length := by
  induction chain with
  | first => intro _ mem; cases mem
  | resumed env appending earlier _ _ _ ih =>
    intro inv mem
    rcases List.mem_cons.mp mem with rfl | older
    · exact earlier.pending.2
    · exact ih inv older

/-- Every invocation before the current one is one a run reaches. -/
theorem Invocations.reached {cfg : PipelineConfig} {done : List (PipelineState × List Task × PipelineState)}
    {began : PipelineState} (chain : Invocations cfg done began) :
    ∀ inv ∈ done, Reachable cfg inv.1 inv.2.1 inv.2.2 := by
  induction chain with
  | first => intro _ mem; cases mem
  | resumed env appending _ reached _ _ ih =>
    intro inv mem
    rcases List.mem_cons.mp mem with rfl | older
    · exact reached
    · exact ih inv older

/-- Each key's last journal row, as an invocation read it as it began, is a row of the journal
it read then. -/
theorem Reachable.lastRows_read {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) : ∀ row ∈ s.lastRows, row ∈ journalRows cfg.format began.journal := by
  rw [h.lastRows_began]
  rcases h.began_resumed with rfl | ⟨_, _, _, _, _, _, _, _, _, rfl⟩
  · intro _ mem; cases mem
  · exact lastRows_subset _

/-- In every state of an invocation, of every result whose journal row could not be written, of a
task that had a marker at a place then, the markers hold one of its key at that place or later:
a start writes it anew at the rows the journal reads then, which are no fewer, and the task's end
and its deferral leave it (`unmarkEnded`, `unmarkDeferred`). -/
theorem Invocations.failed_marked {cfg : PipelineConfig} {done : List (PipelineState × List Task × PipelineState)}
    {began : PipelineState} (chain : Invocations cfg done began) {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) :
    ∀ key p, (key, some p) ∈ s.failed → ∃ q, (key, q) ∈ s.inflight ∧ p ≤ q :=
  (h.markersKept chain.pending.2).2

/-- No attempt that an earlier end cut, and none whose journal row could not be written, is one a
resume goes by. Of the task of every `finished` event of a `skipped` result in the queue's log
of an invocation, of key `k`: of every in-flight marker of `k` that any earlier invocation left
as it ended, the journal the invocation read as it began holds a row of `k` from the marker's
place on; every task of `k` that ran as an earlier invocation ended, its life of emitted rows
begun or its kind one that emits none, left such a marker, for a task whose life could not begin
did not start (`Reachable.unbegun_unrun`); and of every result of `k` whose row could not be
written in an earlier invocation, of an attempt that started with a marker at a place, the
journal holds a row of `k` from that place on. So the
key's last row, which the skip goes by, was recorded after every attempt of the task that an end
cut began, and after every attempt of it whose row could not be written. -/
theorem Invocations.skipped_followed {cfg : PipelineConfig} {done : List (PipelineState × List Task × PipelineState)}
    {began : PipelineState} (chain : Invocations cfg done began) {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) {result : TaskResult}
    (finished : QueueEvent.finished result ∈ s.queue.log) (skipped : result.stop = Stop.skipped) :
    ∀ inv ∈ done, (∀ place, (result.task.key, place) ∈ inv.2.2.inflight →
        ∃ row ∈ (journalRows cfg.format began.journal).drop place, row.key = result.task.key)
      ∧ (∀ e ∈ inv.2.2.queue.running, e.task.key = result.task.key → inv.2.2.unbegun cfg e.task.key = false →
        ∃ place, (result.task.key, place) ∈ inv.2.2.inflight)
      ∧ ∀ place, (result.task.key, some place) ∈ inv.2.2.failed →
        ∃ row ∈ (journalRows cfg.format began.journal).drop place, row.key = result.task.key := by
  intro inv mem
  obtain ⟨env, skips⟩ := h.skipped_accepted finished skipped
  obtain ⟨row, found, uncut, _⟩ := queueEnv_skip_row s env result.task skips
  have notCut : began.unfinished.contains result.task.key = false := by
    rw [← h.unfinished_began]; exact uncut
  have rowKey : row.key = result.task.key := by simpa using List.find?_some found
  have hasRow : row ∈ journalRows cfg.format began.journal := h.lastRows_read row (List.mem_of_find?_eq_some found)
  have endedJ : began.journal.endLine = began.journal := Log.endLine_ended h.began_tail
  have markersFollowed : ∀ place, (result.task.key, place) ∈ inv.2.2.inflight →
      ∃ row ∈ (journalRows cfg.format began.journal).drop place, row.key = result.task.key := by
    intro place marked
    have left : (result.task.key, place) ∈ leftMarkers done :=
      List.mem_flatMap.mpr ⟨inv, mem, marked⟩
    obtain ⟨_, _, now⟩ := chain.pending.1 _ left
    rw [endedJ] at now
    rcases now with followed | ⟨cut, _⟩ | none
    · exact followed
    · rw [notCut] at cut; cases cut
    · exact absurd rowKey (none row hasRow)
  refine ⟨markersFollowed, fun e runs same begun => ?_, fun place failed => ?_⟩
  · obtain ⟨n, marked, _⟩ := (chain.reached inv mem).marked_running e (.inl runs) begun
    exact ⟨n, same ▸ marked⟩
  · obtain ⟨q, marked, le⟩ := ((chain.reached inv mem).markersKept (chain.began_below inv mem)).2 _ place failed
    exact followed_mono le (markersFollowed q marked)

end PipelineState

/-- info: 'Contraagent.PipelineState.Invocations.skipped_followed' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Invocations.skipped_followed

end Contraagent
