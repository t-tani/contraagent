import Contraagent.Pipeline.Pipeline.Handed
import Contraagent.Pipeline.Pipeline.Retried
import Contraagent.Pipeline.Pipeline.CancelledUnheld
import Contraagent.Dispatch.Queue.Runs
import Contraagent.Runs.Files.Ended
import Contraagent.Dispatch.Queue.GoesOn

/-!
# A resume finds the attempts the end cut

A task's in-flight marker holds how many rows the journal read as the task started
(`_mark_started`); a task whose kind emits rows and whose life of them could not begin as it
started (`unbegun`) does not start, and writes no marker (`NotStarted`). The task's end or its
deferral removes the marker (`_unmark`), but for a key a
row of whose results could not be written in the invocation (`unmarkEnded`, `unmarkDeferred`),
and for the deferral of a key whose attempt the end of the previous invocation cut. The run
appends the row of each result to the journal's log: the append flushes before it returns, and
a full disk may cut it short, after which the run goes on (`failed`). So a power loss cuts the
append that was under way as the invocation ended, the row of an attempt of a task that ran
(`PipelineState.resume`), and the journal's last line may also be the first bytes of a row whose
append raised.

The rows a journal reads once its line with no end is ended (`Log.endLine`) are the rows it
reads, and the row of that line when every byte of it reached the disk; every append adds its
row to them when every byte of it but the newline reached the disk, cut or not
(`journalRows_endLine_append`). A resume ends that line before it reads the journal, so every
invocation begins with a journal whose last line is ended (`Reachable.began_tail`) and with no
row that could not be written (`Reachable.began_failed`). In every state an invocation reaches
(`Reachable.journalKept`), the journal's last line is ended unless an append was cut short; the
row that ending it would add is of a key a row of which could not be written; and of every key
of a task that runs, whose life began or whose kind emits no rows, the run directory holds a
marker, at a place no later than the rows the journal reads, and the journal, once its line is
ended, holds no row of the key from that place on, unless a row of the key could not be written
in the invocation (`Reachable.marked_running`). The same holds of every key of a task that waits,
queued, for an answer with its attempt going on: a run of it ended with the stop `asked`, and the
run keeps its marker while it waits and when it runs again (`handle` changes no file for `asked`
and `continued`). The queue reports a task's start as the task joins those that run with a new
attempt, and a result, an end or a deferral only of a key no running task and no such waiting
task has, so its log shows an attempt of the key going on (`attemptIn`,
`Reachable.attempts_logged` in `Pipeline/Pipeline/GoesOn.lean`), and the run handles them in that
order. The run's handling of the queue's events, one by one, keeps this
(`FilesKeep`). With no row that could not be written, the journal's last line is ended and no
row of a running task's key follows its marker (`Reachable.marked`).

So the resume that follows names as cut the key of every task that ran as the invocation ended,
or waited for an answer, its life begun or its kind one that emits no rows
(`Reachable.running_unfinished`), and the key
of a row of such a task whose append was cut before every byte of the row reached the disk
(`Reachable.appending_unfinished`), unless its marker does not read and the journal holds no row
of the key. These two assume that no row of the key could not be written in the invocation, as
`Reachable.marked` assumes of every key, and the three are false without it. An attempt of the
task ends with a stop the queue retries, and the append of its row fails after every byte of the
row but the newline reached the disk. The queue starts the task again, and the start marks the
rows the journal reads, which do not count that line. The row of another task is appended whole,
and its newline ends the line, so the journal reads the earlier attempt's row after the marker. A
power loss follows: the resume finds that row after the marker, does not name the key as cut,
and reads a row of the key.

Such a row does not make a resume skip the task. Of every key of a task that runs or waits for an
answer, whose life began or whose kind emits no rows, every row that the journal reads after its marker, once its
line with no end is ended, is the row of a result of the key that the queue reported in the
invocation, ok as that result is (`Reachable.revived`). The queue runs the task after that
result, so it retried it, and the result is not ok (`Reachable.retried_failed`,
`Pipeline/Pipeline/Retried.lean`): a runner returns an ok outcome only with a stop the queue
does not retry, and the queue holds no task of the id of a result it does not retry. The
resume's skip goes by the key's last row, which follows the marker when any row of the key does
(`lastRow_after`), and only by an ok row. So, when the ids `uuid4` made in the invocation do not
collide, the resume does not skip a task of the key of a task that ran as the invocation ended,
or waited for an answer, its life begun or its kind one that emits no rows, whatever rows of it
could not be written
(`Reachable.running_not_skipped`, with `unfinished_not_skipped` for a key it names as cut),
unless the run was appending the row of that task's attempt, every byte of it reached the disk,
and its marker reads. `Pipeline/Pipeline/Kept.lean` follows the results whose row could not be
written across invocations, with no hypothesis on them either.

Each of these speaks of a task whose life began or whose kind emits no rows, and is false of a
task whose life could not begin, which writes no marker: the resume may judge it by an earlier
row of its key. That task did not start, and ran no session (`Reachable.unbegun_unrun`). Every place a marker holds is no later than the rows the journal
reads, in every state a run reaches (`Reachable.markers_below`), so a row that reached the disk
whole as the invocation ended, its newline perhaps not, with the newline before it that ended a
line with no end, follows every marker of its key, and of a marker that reads, makes its key not
cut (`Reachable.whole_row_finished`), as `unfinishedKeys_row` says: the attempt finished. The
markers hold one marker of each key (`Reachable.markersOnce`). And a task that the queue of the
next invocation skips did not run as the earlier one ended, its life begun or its kind one that
emits no rows, but for an attempt whose row reached the disk whole (`Reachable.skipped_unrun`).
`Pipeline/Pipeline/Kept.lean` follows a marker across every later invocation.
-/

namespace Contraagent

variable {cause : CancelCause}

/-! ## The rows of a journal after one append -/

/-- No journal row is written as an empty line. -/
theorem journalRow_nonempty (format : RowFormat JournalRow) (row : JournalRow) : format.render row ≠ [] :=
  format.render_ne_nil (a := { key := "a", ok := true, stop := "" }) (b := { key := "b", ok := true, stop := "" })
    (fun same => absurd (congrArg JournalRow.key same) (by decide)) row

/-- An append of rows whose bytes all reach the file, given more bytes than it writes. -/
theorem Log.append_enough (log : Log) (rows : List Line) {written : Nat} (enough : (log.data rows).length ≤ written) :
    log.append rows written = log.append rows (log.data rows).length := by
  unfold Log.append
  split
  · rfl
  · rw [List.take_of_length_le enough, List.take_of_length_le (Nat.le_refl _)]

/-- The rows a journal reads after one append of `row`, when its line with no end is no row:
the rows it read, and `row` when every byte of the append reached the file. -/
theorem journalRows_append_one (format : RowFormat JournalRow) (log : Log) (row : JournalRow) (written : Nat)
    (tail : format.parse log.tail = none) :
    journalRows format (log.append [format.render row] written)
      = journalRows format log ++ (if (log.data [format.render row]).length ≤ written then [row] else []) := by
  have plain : ∀ line ∈ [format.render row], newline ∉ line := fun line held => by
    simp only [List.mem_singleton] at held
    rw [held]
    exact format.plain row
  split
  · rename_i all
    rw [journalRows, Log.append_whole log _ plain (by simp) written all]
    simp only [Log.rows, Log.read, List.filterMap_append]
    split
    · simp [format.whole, journalRows, Log.rows, Log.read]
    · simp [tail, format.whole, journalRows, Log.rows, Log.read]
  · rename_i cut
    have short : written < (log.data [format.render row]).length := by omega
    unfold Log.append
    simp only [List.isEmpty_cons, Bool.false_eq_true, ↓reduceIte, List.append_nil]
    unfold Log.data at short ⊢
    simp only [List.flatMap_cons, List.flatMap_nil, List.append_nil] at short ⊢
    have line := format.plain row
    by_cases ended : log.tail.isEmpty = true
    · simp only [ended, ↓reduceIte, List.nil_append, List.length_append, List.length_cons, List.length_nil] at short ⊢
      rw [List.take_append_of_le_length (by omega), Log.write_plain log _ (Log.take_plain line written)]
      rfl
    · simp only [ended, Bool.false_eq_true, ↓reduceIte, List.length_append, List.length_cons,
        List.length_nil] at short ⊢
      cases written with
      | zero => simp [Log.write]
      | succ w =>
        rw [List.singleton_append, List.take_succ_cons, ← List.singleton_append, Log.write_append,
          List.take_append_of_le_length (by omega)]
        have ends : log.write [newline] = { lines := log.lines ++ [log.tail], tail := [] } := by
          simp [Log.write, Log.push]
        rw [ends, Log.write_plain _ _ (Log.take_plain line w)]
        simp [journalRows, Log.rows, Log.read, tail]

/-- An append written whole leaves no line with no end. -/
theorem append_whole_tail (format : RowFormat JournalRow) (log : Log) (row : JournalRow) :
    (log.append [format.render row] (log.data [format.render row]).length).tail = [] :=
  (Log.rows_append_whole_any format log row).2

/-- The rows a resume reads after an append of `row` that may be cut, to a journal whose last
line is ended, once it ends the line the append left with no end (`Log.endLine`): the rows the
journal read, and `row` when every byte of it reached the file, its newline perhaps not. The
first bytes of `row` alone are a line that is no row. -/
theorem journalRows_append_ended (format : RowFormat JournalRow) (log : Log) (row : JournalRow) (written : Nat)
    (ended : log.tail = []) :
    journalRows format (log.append [format.render row] written).endLine
      = journalRows format log ++ (if (format.render row).length ≤ written then [row] else []) :=
  Log.rows_cut_ended format log ended row (journalRow_nonempty format row) written

/-- The row an append of `row` adds to the rows a journal reads once its line with no end is
ended: `row`, when every byte of the append but its last newline reached the file. -/
def reachedRow (format : RowFormat JournalRow) (journal : Log) (row : JournalRow) (written : Nat) : List JournalRow :=
  if (journal.data [format.render row]).length ≤ written + 1 then [row] else []

/-- The rows a journal reads once its line with no end is ended, after an append of `row`, cut
or not: those it read so, and the row when every byte of it reached the file. -/
theorem journalRows_endLine_append (format : RowFormat JournalRow) (journal : Log) (row : JournalRow) (written : Nat) :
    journalRows format (journal.append [format.render row] written).endLine
      = journalRows format journal.endLine ++ reachedRow format journal row written :=
  Log.rows_append_endLine format journal row (journalRow_nonempty format row) written

/-- An append written whole ends the journal's last line: what it reads is what it reads once
that line is ended. -/
theorem journalRows_whole_ended (format : RowFormat JournalRow) (journal : Log) (row : JournalRow) {written : Nat}
    (whole : (journal.data [format.render row]).length ≤ written) :
    (journal.append [format.render row] written).tail = [] := by
  rw [Log.append_enough journal _ whole]
  exact append_whole_tail format journal row

/-- The rows a journal reads are the first rows it reads once its line with no end is ended,
which add the row of that line at most. -/
theorem journalRows_endLine_prefix (format : RowFormat JournalRow) (journal : Log) :
    journalRows format journal <+: journalRows format journal.endLine :=
  Log.rows_endLine_prefix format journal

theorem journalRows_append_prefix (format : RowFormat JournalRow) (journal : Log) (row : JournalRow) (written : Nat) :
    journalRows format journal <+: journalRows format (journal.append [format.render row] written) :=
  Log.rows_prefix format journal _ (format.plain_each [row]) written

/-- What an append adds to the rows a journal reads once its line is ended, past the rows it
reads: the row of the line with no end it had, and the row appended. -/
theorem endLine_drop_append (format : RowFormat JournalRow) (journal : Log) (row : JournalRow) (written : Nat) :
    ∀ other ∈ (journalRows format (journal.append [format.render row] written).endLine).drop
        (journalRows format (journal.append [format.render row] written)).length,
      other ∈ (journalRows format journal.endLine).drop (journalRows format journal).length ∨ other = row := by
  intro other held
  have grew := (journalRows_append_prefix format journal row written).length_le
  have below := (journalRows_endLine_prefix format journal).length_le
  rw [journalRows_endLine_append] at held
  have inDrop : other ∈ (journalRows format journal.endLine ++ reachedRow format journal row written).drop
      (journalRows format journal).length := by
    have later : (journalRows format journal.endLine ++ reachedRow format journal row written).drop
          (journalRows format (journal.append [format.render row] written)).length
        = ((journalRows format journal.endLine ++ reachedRow format journal row written).drop
          (journalRows format journal).length).drop
          ((journalRows format (journal.append [format.render row] written)).length
            - (journalRows format journal).length) := by
      rw [List.drop_drop]
      congr 1
      omega
    rw [later] at held
    exact List.mem_of_mem_drop held
  rw [List.drop_append_of_le_length below] at inDrop
  rcases List.mem_append.mp inDrop with old | new
  · exact .inl old
  · unfold reachedRow at new
    split at new
    · exact .inr (List.mem_singleton.mp new)
    · cases new

/-- A row after a place no later than the rows a journal read is after those rows. -/
theorem mem_drop_append {rows : List JournalRow} {n : Nat} (le : n ≤ rows.length) (more : List JournalRow)
    {row : JournalRow} (held : row ∈ (rows ++ more).drop n) : row ∈ rows.drop n ∨ row ∈ more := by
  rw [List.drop_append_of_le_length le] at held
  exact List.mem_append.mp held

namespace PipelineState

/-! ## What the run's handling of an event does to the journal and the markers -/

/-- A start leaves the journal and the results whose row could not be written as they were, and
of every other key whether its life could not begin; and it writes the task's marker anew, of a
task that has what it needs to start, or leaves the markers as they were, of a task whose life
could not begin (`unbegun`), which does not start. -/
theorem handle_start (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (task : Task)
    (attempt running slots : Nat) :
    (handle cfg env s (.start task attempt running slots)).journal = s.journal
      ∧ (handle cfg env s (.start task attempt running slots)).failed = s.failed
      ∧ (∀ key, key ≠ task.key →
          (handle cfg env s (.start task attempt running slots)).unbegun cfg key = s.unbegun cfg key)
      ∧ (((handle cfg env s (.start task attempt running slots)).inflight
            = (task.key, (journalRows cfg.format s.journal).length) :: s.inflight.filter (·.1 != task.key)
          ∧ (handle cfg env s (.start task attempt running slots)).unbegun cfg task.key = false)
        ∨ ((handle cfg env s (.start task attempt running slots)).inflight = s.inflight
          ∧ (handle cfg env s (.start task attempt running slots)).unbegun cfg task.key = true)) := by
  simp only [handle]
  split
  · rename_i failed
    simp only [Bool.and_eq_true] at failed
    split <;> exact ⟨rfl, rfl, fun _ _ => rfl, .inr ⟨rfl, failed.1⟩⟩
  · split
    · refine ⟨rfl, rfl, fun key other => ?_, .inl ⟨rfl, ?_⟩⟩
      · simp only [unbegun, place, readNotices, FlowDriverState.decided, withNotices, mark, beginLife, withPolled,
          lookup_set, other, ↓reduceIte]
        rfl
      · simp [unbegun, place, readNotices, withNotices, mark, beginLife, withPolled]
    · rename_i begun
      exact ⟨rfl, rfl, fun _ _ => rfl, .inl ⟨rfl, Bool.eq_false_iff.mpr begun⟩⟩

theorem handle_result (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (r : TaskResult) (attempt : Nat) :
    (handle cfg env s (.result r attempt)).journal = s.journal.append [cfg.format.render (s.rowOf cfg env r)] env.written
      ∧ (handle cfg env s (.result r attempt)).inflight = s.inflight
      ∧ (handle cfg env s (.result r attempt)).failed
        = if (s.journal.data [cfg.format.render (s.rowOf cfg env r)]).length ≤ env.written then s.failed
          else s.failedWith r.task.key :=
  ⟨rfl, rfl, rfl⟩

theorem handle_ended (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (r : TaskResult) (attempt : Nat) :
    (handle cfg env s (.ended r attempt)).journal = s.journal
      ∧ (handle cfg env s (.ended r attempt)).inflight
        = (if s.failed.any (·.1 == r.task.key) then s.inflight else s.inflight.filter (·.1 != r.task.key))
      ∧ (handle cfg env s (.ended r attempt)).failed = s.failed :=
  ⟨rfl, rfl, rfl⟩

theorem handle_deferred (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (task : Task)
    (cause : Option DeferralCause) :
    (handle cfg env s (.deferred task cause)).journal = s.journal
      ∧ (handle cfg env s (.deferred task cause)).inflight
        = (if s.unfinished.contains task.key || s.failed.any (·.1 == task.key) then s.inflight
          else s.inflight.filter (·.1 != task.key))
      ∧ (handle cfg env s (.deferred task cause)).failed = s.failed :=
  ⟨rfl, rfl, rfl⟩

/-- An asked end changes nothing of the run but the queue: the task waits, its marker kept. -/
theorem handle_asked (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (task : Task) (number : Nat) :
    handle cfg env s (.asked task number) = { s with queue := (handle cfg env s (.asked task number)).queue } :=
  wakeAnswered_shape s cfg task.key number

theorem handle_unfinished (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (event : QueueEvent) :
    (handle cfg env s event).unfinished = s.unfinished :=
  (extends_handle cfg env s event).unfinished

/-- A property of the journal's log, the in-flight markers, the results whose row could not be
written and the keys whose life of emitted rows could not begin (`unbegun`), given the events of
the queue the run handled (`seen`, the latest first), that the run's handling of each event
keeps in an invocation whose resume read `U` as the keys whose attempts the end cut. -/
def FilesKeep (cfg : PipelineConfig) (U : List Key)
    (Q : List QueueEvent → Log → List (Key × Nat) → List (Key × Option Nat) → (Key → Bool) → Prop) : Prop :=
  ∀ env s event seen, s.unfinished = U → Q seen s.journal s.inflight s.failed (s.unbegun cfg) →
    Q (event :: seen) (handle cfg env s event).journal (handle cfg env s event).inflight (handle cfg env s event).failed
      ((handle cfg env s event).unbegun cfg)

theorem FilesKeep.handleAll {cfg : PipelineConfig} {U : List Key}
    {Q : List QueueEvent → Log → List (Key × Nat) → List (Key × Option Nat) → (Key → Bool) → Prop}
    (keeps : FilesKeep cfg U Q) (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState) (seen : List QueueEvent), s.unfinished = U →
      Q seen s.journal s.inflight s.failed (s.unbegun cfg) →
      Q (events.reverse ++ seen) (events.foldl (handle cfg env) s).journal (events.foldl (handle cfg env) s).inflight
        (events.foldl (handle cfg env) s).failed ((events.foldl (handle cfg env) s).unbegun cfg) := by
  intro events
  induction events with
  | nil => intro s seen _ h; exact h
  | cons event rest ih =>
    intro s seen u h
    have next := ih _ _ (by rw [handle_unfinished]; exact u) (keeps env s event seen u h)
    simpa using next

theorem FilesKeep.withQueue {cfg : PipelineConfig} {U : List Key}
    {Q : List QueueEvent → Log → List (Key × Nat) → List (Key × Option Nat) → (Key → Bool) → Prop}
    (keeps : FilesKeep cfg U Q) (env : PipelineEnv) {s : PipelineState} {q : QueueState} (u : s.unfinished = U)
    (h : Q s.queue.log s.journal s.inflight s.failed (s.unbegun cfg)) (grew : s.queue.log <:+ q.log) :
    Q (s.withQueue cfg env q).queue.log (s.withQueue cfg env q).journal (s.withQueue cfg env q).inflight
      (s.withQueue cfg env q).failed ((s.withQueue cfg env q).unbegun cfg) := by
  rw [withQueue_log]
  unfold PipelineState.withQueue
  rw [addedEvents_suffix grew]
  exact keeps.handleAll env _ { s with queue := q } _ u h

theorem FilesKeep.tellCancel {cfg : PipelineConfig} {U : List Key}
    {Q : List QueueEvent → Log → List (Key × Nat) → List (Key × Option Nat) → (Key → Bool) → Prop}
    (keeps : FilesKeep cfg U Q) (env : PipelineEnv) {s : PipelineState} (u : s.unfinished = U)
    (h : Q s.queue.log s.journal s.inflight s.failed (s.unbegun cfg)) (key : Key) :
    Q (s.tellCancel cfg env key).queue.log (s.tellCancel cfg env key).journal (s.tellCancel cfg env key).inflight
      (s.tellCancel cfg env key).failed ((s.tellCancel cfg env key).unbegun cfg) := by
  have moved := keeps.withQueue env u h (cancel_suffix (s.queueEnv cfg env) s.queue key)
  unfold PipelineState.tellCancel
  dsimp only
  split
  · exact moved
  · exact moved

theorem FilesKeep.cancelTask {cfg : PipelineConfig} {U : List Key}
    {Q : List QueueEvent → Log → List (Key × Nat) → List (Key × Option Nat) → (Key → Bool) → Prop}
    (keeps : FilesKeep cfg U Q) (env : PipelineEnv) {s : PipelineState} (u : s.unfinished = U)
    (h : Q s.queue.log s.journal s.inflight s.failed (s.unbegun cfg)) (key : Key) (reason : String) :
    Q (s.cancelTask cfg env key reason cause).1.queue.log (s.cancelTask cfg env key reason cause).1.journal
      (s.cancelTask cfg env key reason cause).1.inflight (s.cancelTask cfg env key reason cause).1.failed
      ((s.cancelTask cfg env key reason cause).1.unbegun cfg) :=
  cancelTask_induct (fun t => Q t.queue.log t.journal t.inflight t.failed (t.unbegun cfg)) h fun c =>
    keeps.tellCancel env (s := { s with cancels := c }) u h key

theorem FilesKeep.cancelOne {cfg : PipelineConfig} {U : List Key}
    {Q : List QueueEvent → Log → List (Key × Nat) → List (Key × Option Nat) → (Key → Bool) → Prop}
    (keeps : FilesKeep cfg U Q) (env : PipelineEnv) {s : PipelineState} (u : s.unfinished = U)
    (h : Q s.queue.log s.journal s.inflight s.failed (s.unbegun cfg)) (key : Key) :
    Q (s.cancelOne cfg env key).queue.log (s.cancelOne cfg env key).journal (s.cancelOne cfg env key).inflight
      (s.cancelOne cfg env key).failed ((s.cancelOne cfg env key).unbegun cfg) :=
  keeps.cancelTask env u h key unawaitedReason

theorem FilesKeep.cancelEach {cfg : PipelineConfig} {U : List Key}
    {Q : List QueueEvent → Log → List (Key × Nat) → List (Key × Option Nat) → (Key → Bool) → Prop}
    (keeps : FilesKeep cfg U Q) (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), s.unfinished = U →
      Q s.queue.log s.journal s.inflight s.failed (s.unbegun cfg) →
      Q (keys.foldl (PipelineState.cancelOne cfg env) s).queue.log
        (keys.foldl (PipelineState.cancelOne cfg env) s).journal
        (keys.foldl (PipelineState.cancelOne cfg env) s).inflight
        (keys.foldl (PipelineState.cancelOne cfg env) s).failed
        ((keys.foldl (PipelineState.cancelOne cfg env) s).unbegun cfg) := by
  intro keys
  induction keys with
  | nil => intro s _ h; exact h
  | cons key rest ih =>
    intro s u h
    exact ih _ (by rw [(extends_cancelOne cfg env s key).unfinished]; exact u) (keeps.cancelOne env u h key)

theorem FilesKeep.drive {cfg : PipelineConfig} {U : List Key}
    {Q : List QueueEvent → Log → List (Key × Nat) → List (Key × Option Nat) → (Key → Bool) → Prop}
    (keeps : FilesKeep cfg U Q) (env : PipelineEnv) {s : PipelineState} (u : s.unfinished = U)
    (h : Q s.queue.log s.journal s.inflight s.failed (s.unbegun cfg)) (driver : FlowDriverState) (made : List Task) :
    Q (s.drive cfg env driver made).queue.log (s.drive cfg env driver made).journal
      (s.drive cfg env driver made).inflight (s.drive cfg env driver made).failed
      ((s.drive cfg env driver made).unbegun cfg) := by
  unfold PipelineState.drive
  dsimp only
  refine keeps.cancelEach env _ _ ?_ (keeps.withQueue env (s := (s.withDriver cfg env driver)) u h (extend_suffix _ _ _))
  rw [(extends_withQueue cfg env _ _).unfinished]
  exact u

theorem FilesKeep.taskCall {cfg : PipelineConfig} {U : List Key}
    {Q : List QueueEvent → Log → List (Key × Nat) → List (Key × Option Nat) → (Key → Bool) → Prop}
    (keeps : FilesKeep cfg U Q) (env : PipelineEnv) {s : PipelineState} (u : s.unfinished = U)
    (h : Q s.queue.log s.journal s.inflight s.failed (s.unbegun cfg))
    (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key) (after : List Key) (params : String) :
    Q (s.taskCall cfg env call decl unit asked after params).queue.log (s.taskCall cfg env call decl unit asked after params).journal
      (s.taskCall cfg env call decl unit asked after params).inflight (s.taskCall cfg env call decl unit asked after params).failed
      ((s.taskCall cfg env call decl unit asked after params).unbegun cfg) := by
  unfold PipelineState.taskCall
  split
  · exact h
  · exact keeps.drive env (s := { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made }) u h _ _

/-- In an invocation, the keys whose attempts the end of the previous invocation cut, as the
invocation read them as it began, stay what the resume's skip reads. -/
theorem Reachable.unfinished_began {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) : s.unfinished = began.unfinished := by
  induction h with
  | start => rfl
  | @called _ _ s env call decl unit asked after params node _ made _ ih =>
    rw [taskCall_called made]
    exact (extends_drive cfg env _ _ _).unfinished.trans ih
  | @refused _ _ s env call decl unit asked after params why _ refused ih =>
    rw [taskCall_refused refused]
    exact ih
  | pass env _ ih => exact (extends_withQueue cfg env _ _).unfinished.trans ih
  | done env _ _ _ _ _ _ _ _ _ _ ih => exact (extends_withQueue cfg env _ _).unfinished.trans ih
  | giveUp env _ ih => exact (extends_withQueue cfg env _ _).unfinished.trans ih
  | take _ _ _ _ _ _ ih => exact ih
  | ask _ _ _ _ _ ih => exact ih
  | emit _ _ _ _ _ _ ih => exact ih
  | poll key _ _ _ ih => exact (extends_poll _ key).unfinished.trans ih
  | reserve _ _ _ _ ih => exact ih
  | stop _ ih => exact ih
  | settle _ _ _ _ ih => exact ih
  | personNotice _ _ _ ih => exact ih
  | notify key id text _ ih => rcases notify_cases cfg _ key id text with is | is <;> rw [is] <;> exact ih
  | resume _ _ _ _ _ _ => rfl
  | question _ _ _ _ _ _ _ ih => exact ih
  | @pollAsk _ _ s key written _ _ _ ih => rw [(pollAsk_step cfg s key written).shape]; exact ih
  | handAnswer _ _ _ _ _ _ _ ih => exact ih
  | @answer _ _ s key number text _ ih => rw [(answer_step cfg s key number text).shape]; exact ih
  | @closeAsked _ _ s env ready now lost _ ih => rw [(closeAsked_step cfg s env ready now lost).shape]; exact ih
  | readNotices _ _ ih => exact ih
  | cancelTask env key reason _ _ ih => exact (extends_cancelTask cfg env _ key reason).unfinished.trans ih
  | @deadline _ _ s env call seconds inside reached ih =>
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact (extends_drive cfg _ _ _ _).unfinished.trans ih
  | _ => rename_i ih; exact (extends_drive cfg _ _ _ _).unfinished.trans ih

/-- The queue's poll leaves as it is whether the life of a key could not begin: it changes the
entry of a key that has one. -/
theorem poll_unbegun (cfg : PipelineConfig) (s : PipelineState) (key : Key) :
    (s.poll cfg key).unbegun cfg = s.unbegun cfg := by
  funext other
  unfold PipelineState.poll
  split
  · rfl
  · rename_i count entry
    split
    · simp only [unbegun, withPolled, lookup_set]
      by_cases same : other = key
      · subst same; simp [entry]
      · simp [same]
    · rfl

/-- A property that the run's handling of each event keeps holds in every state an invocation
reaches, with the queue's log, when it held, with no event, of the journal's log, the markers,
the results whose row could not be written and the keys whose life could not begin that the
invocation began with. -/
theorem Reachable.files {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s)
    {Q : List QueueEvent → Log → List (Key × Nat) → List (Key × Option Nat) → (Key → Bool) → Prop}
    (keeps : FilesKeep cfg began.unfinished Q)
    (start : Q [] began.journal began.inflight began.failed (began.unbegun cfg)) :
    Q s.queue.log s.journal s.inflight s.failed (s.unbegun cfg) := by
  induction h with
  | start => exact start
  | called env call decl unit asked after params _ reached _ _ ih =>
    exact keeps.taskCall env reached.unfinished_began (ih keeps start) call decl unit asked after params
  | refused env call decl unit asked after params _ reached _ ih =>
    exact keeps.taskCall env reached.unfinished_began (ih keeps start) call decl unit asked after params
  | pass env reached ih => exact keeps.withQueue env reached.unfinished_began (ih keeps start) (pass_suffix _ _ _ _)
  | done env _ _ _ reached _ _ _ _ _ _ ih =>
    exact keeps.withQueue env reached.unfinished_began (ih keeps start) (done_suffix _ _ _ _ _ _ _)
  | giveUp env reached ih => exact keeps.withQueue env reached.unfinished_began (ih keeps start) (giveUp_suffix _ _)
  | take _ _ _ _ _ _ ih => exact ih keeps start
  | ask _ _ _ _ _ ih => exact ih keeps start
  | emit _ _ _ _ _ _ ih => exact ih keeps start
  | @poll _ _ s key _ _ _ ih =>
    rw [poll_unbegun]
    have same : (s.poll cfg key).queue = s.queue ∧ (s.poll cfg key).journal = s.journal
        ∧ (s.poll cfg key).inflight = s.inflight ∧ (s.poll cfg key).failed = s.failed := by
      unfold PipelineState.poll
      split
      · exact ⟨rfl, rfl, rfl, rfl⟩
      · split
        · exact ⟨rfl, rfl, rfl, rfl⟩
        · exact ⟨rfl, rfl, rfl, rfl⟩
    rw [same.1, same.2.1, same.2.2.1, same.2.2.2]
    exact ih keeps start
  | reserve _ _ _ _ ih => exact ih keeps start
  | stop _ ih => exact ih keeps start
  | settle _ _ _ _ ih => exact ih keeps start
  | personNotice _ _ _ ih => exact ih keeps start
  | notify key id text _ ih =>
    rcases notify_cases cfg _ key id text with is | is <;> rw [is] <;> exact ih keeps start
  | resume _ _ _ _ _ _ => exact start
  | create env _ reached _ ih => exact keeps.drive env reached.unfinished_began (ih keeps start) _ _
  | wait env _ _ reached _ ih => exact keeps.drive env reached.unfinished_began (ih keeps start) _ _
  | iterate env _ _ reached _ ih => exact keeps.drive env reached.unfinished_began (ih keeps start) _ _
  | iterateAsks env _ _ reached _ ih => exact keeps.drive env reached.unfinished_began (ih keeps start) _ _
  | arrivals env _ _ reached _ ih => exact keeps.drive env reached.unfinished_began (ih keeps start) _ _
  | addSource env _ _ reached _ ih => exact keeps.drive env reached.unfinished_began (ih keeps start) _ _
  | started env _ reached _ ih => exact keeps.drive env reached.unfinished_began (ih keeps start) _ _
  | question _ _ _ _ _ _ _ ih => exact ih keeps start
  | @pollAsk _ _ s key written _ _ _ ih => rw [(pollAsk_step cfg s key written).shape]; exact ih keeps start
  | handAnswer _ _ _ _ _ _ _ ih => exact ih keeps start
  | @answer _ _ s key number text _ ih => rw [(answer_step cfg s key number text).shape]; exact ih keeps start
  | @closeAsked _ _ s env ready now lost _ ih => rw [(closeAsked_step cfg s env ready now lost).shape]; exact ih keeps start
  | readNotices _ _ ih => exact ih keeps start
  | awaitOutcome _ _ _ _ reached _ _ ih => exact keeps.drive _ reached.unfinished_began (ih keeps start) _ _
  | cancelTask env key reason reached _ ih =>
    exact keeps.cancelTask env reached.unfinished_began (ih keeps start) key reason
  | @deadline _ _ s env call seconds inside reached ih =>
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih keeps start
    · exact keeps.drive _ reached.unfinished_began (ih keeps start) _ _
  | _ => rename_i reached ih; exact keeps.drive _ reached.unfinished_began (ih keeps start) _ _

/-! ## The markers of the tasks that run -/

/-- Every invocation begins with a journal whose last line is ended: the run's first state has
no journal, and a resume ends the line with no end before it reads the journal. -/
theorem Reachable.began_tail {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) : began.journal.tail = [] := by
  rcases h.began_resumed with rfl | ⟨_, _, _, _, _, _, _, _, _, rfl⟩
  · rfl
  · exact Log.changeRows_ended _ _ (Log.endLine_tail _) _

/-- Every invocation begins with no result whose row could not be written. -/
theorem Reachable.began_failed {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) : began.failed = [] := by
  rcases h.began_resumed with rfl | ⟨_, _, _, _, _, _, _, _, _, rfl⟩
  · rfl
  · rfl

/-- What holds of the journal's log, the markers and the results whose row could not be written,
given the events of the queue the run handled (`seen`) and the keys whose life of emitted rows
could not begin (`unbegun`). The journal's last line is ended unless an append was cut short.
The row that ending that line would add is of a key a row of which could not be written. And of
every key the log `seen` shows an attempt of going on (`attemptIn`) whose life began, or whose
kind emits no rows, the markers hold one, at a place no later than the rows the journal reads, from which on the
journal, once its line is ended, holds no row of the key, unless a row of the key could not be
written. A task whose life could not begin does not start, and writes no marker. -/
structure JournalKept (cfg : PipelineConfig) (seen : List QueueEvent) (journal : Log) (inflight : List (Key × Nat))
    (failed : List (Key × Option Nat)) (unbegun : Key → Bool) : Prop where
  tail : failed = [] → journal.tail = []
  cut : ∀ row ∈ (journalRows cfg.format journal.endLine).drop (journalRows cfg.format journal).length,
    failed.any (·.1 == row.key) = true
  running : ∀ key, attemptIn key seen = true → unbegun key = false →
    ∃ n, (key, n) ∈ inflight ∧ n ≤ (journalRows cfg.format journal).length
      ∧ ((∀ row ∈ (journalRows cfg.format journal.endLine).drop n, row.key ≠ key) ∨ failed.any (·.1 == key) = true)

theorem journalKept_keeps (cfg : PipelineConfig) (U : List Key) : FilesKeep cfg U (JournalKept cfg) := by
  intro env s event seen _ kept
  cases event with
  | start task attempt running slots =>
    obtain ⟨journal, failed, others, marked⟩ := handle_start cfg env s task attempt running slots
    rw [journal, failed]
    refine ⟨kept.tail, kept.cut, fun key runs begun => ?_⟩
    simp only [attemptIn, Bool.or_eq_true, beq_iff_eq] at runs
    by_cases same : task.key = key
    · subst same
      rcases marked with ⟨inflight, _⟩ | ⟨_, unbegun⟩
      · rw [inflight]
        refine ⟨_, List.mem_cons_self, Nat.le_refl _, ?_⟩
        by_cases noted : s.failed.any (·.1 == task.key) = true
        · exact .inr noted
        · refine .inl fun row held its => noted ?_
          rw [← its]
          exact kept.cut row held
      · rw [unbegun] at begun
        cases begun
    · rw [others key fun eq => same eq.symm] at begun
      obtain ⟨n, mem, le, none⟩ := kept.running key (runs.resolve_left same) begun
      refine ⟨n, ?_, le, none⟩
      rcases marked with ⟨inflight, _⟩ | ⟨inflight, _⟩ <;> rw [inflight]
      · exact List.mem_cons_of_mem _ (List.mem_filter.mpr ⟨mem, by simpa using fun eq => same eq.symm⟩)
      · exact mem
  | result r attempt =>
    obtain ⟨journal, inflight, failed⟩ := handle_result cfg env s r attempt
    rw [journal, inflight, failed]
    have grew := (journalRows_append_prefix cfg.format s.journal (s.rowOf cfg env r) env.written).length_le
    have more : ∀ key, s.failed.any (·.1 == key) = true →
        (if (s.journal.data [cfg.format.render (s.rowOf cfg env r)]).length ≤ env.written then s.failed
          else s.failedWith r.task.key).any (·.1 == key) = true := by
      intro key had
      split
      · exact had
      · simp only [failedWith, List.any_cons, had, Bool.or_true]
    refine ⟨fun none => ?_, fun row held => ?_, fun key runs begun => ?_⟩
    · split at none
      · rename_i whole
        exact journalRows_whole_ended cfg.format s.journal (s.rowOf cfg env r) whole
      · simp [failedWith] at none
    · by_cases whole : (s.journal.data [cfg.format.render (s.rowOf cfg env r)]).length ≤ env.written
      · have ended := journalRows_whole_ended cfg.format s.journal (s.rowOf cfg env r) whole
        rw [Log.endLine_ended ended, List.drop_length] at held
        cases held
      · simp only [whole, ↓reduceIte]
        rcases endLine_drop_append cfg.format s.journal (s.rowOf cfg env r) env.written row held with old | new
        · simp only [failedWith, List.any_cons, kept.cut row old, Bool.or_true]
        · rw [new]
          simp [failedWith, PipelineState.rowOf, recordAttempt]
    · simp only [attemptIn, Bool.and_eq_true, bne_iff_ne, ne_eq] at runs
      obtain ⟨n, mem, le, none⟩ := kept.running key runs.2 begun
      refine ⟨n, mem, Nat.le_trans le grew, ?_⟩
      rcases none with none | had
      · left
        intro row held
        rw [journalRows_endLine_append] at held
        rcases mem_drop_append (Nat.le_trans le (journalRows_endLine_prefix cfg.format s.journal).length_le) _ held
          with old | new
        · exact none row old
        · unfold reachedRow at new
          split at new
          · simp only [List.mem_singleton] at new
            rw [new]
            exact runs.1
          · cases new
      · exact .inr (more key had)
  | ended r attempt =>
    obtain ⟨journal, inflight, failed⟩ := handle_ended cfg env s r attempt
    rw [journal, inflight, failed]
    refine ⟨kept.tail, kept.cut, fun key runs begun => ?_⟩
    simp only [attemptIn, Bool.and_eq_true, bne_iff_ne, ne_eq] at runs
    obtain ⟨n, mem, le, none⟩ := kept.running key runs.2 begun
    refine ⟨n, ?_, le, none⟩
    split
    · exact mem
    · exact List.mem_filter.mpr ⟨mem, by simpa using fun eq => runs.1 eq.symm⟩
  | deferred task cause =>
    obtain ⟨journal, inflight, failed⟩ := handle_deferred cfg env s task cause
    rw [journal, inflight, failed]
    refine ⟨kept.tail, kept.cut, fun key runs begun => ?_⟩
    simp only [attemptIn, Bool.and_eq_true, bne_iff_ne, ne_eq] at runs
    obtain ⟨n, mem, le, none⟩ := kept.running key runs.2 begun
    refine ⟨n, ?_, le, none⟩
    split
    · exact mem
    · exact List.mem_filter.mpr ⟨mem, by simpa using fun eq => runs.1 eq.symm⟩
  | queued task => exact ⟨kept.tail, kept.cut, fun key runs => kept.running key runs⟩
  | duplicateKeyRefused task => exact ⟨kept.tail, kept.cut, fun key runs => kept.running key runs⟩
  | retry task stop waitS => exact ⟨kept.tail, kept.cut, fun key runs => kept.running key runs⟩
  | throttle task slots => exact ⟨kept.tail, kept.cut, fun key runs => kept.running key runs⟩
  | finished r => exact ⟨kept.tail, kept.cut, fun key runs => kept.running key runs⟩
  | continued task attempt running slots => exact ⟨kept.tail, kept.cut, fun key runs => kept.running key runs⟩
  | asked task number =>
    rw [handle_asked]
    exact ⟨kept.tail, kept.cut, fun key runs => kept.running key runs⟩

/-- The journal's last line is ended; and of every key the log `seen` shows an attempt of going
on (`attemptIn`) whose life began, or whose kind emits no rows, the markers hold one, at a place no later than the rows the
journal reads, from which on the journal holds no row of the key. -/
def MarkedRunning (cfg : PipelineConfig) (seen : List QueueEvent) (journal : Log) (inflight : List (Key × Nat))
    (unbegun : Key → Bool) : Prop :=
  journal.tail = []
    ∧ ∀ key, attemptIn key seen = true → unbegun key = false →
      ∃ n, (key, n) ∈ inflight ∧ n ≤ (journalRows cfg.format journal).length
        ∧ ∀ row ∈ (journalRows cfg.format journal).drop n, row.key ≠ key

/-- The rows a journal whose last line is ended reads after the run appends a row whole. -/
theorem journalRows_record (cfg : PipelineConfig) (journal : Log) (row : JournalRow) (ended : journal.tail = []) :
    journalRows cfg.format (journal.append [cfg.format.render row] (journal.data [cfg.format.render row]).length)
      = journalRows cfg.format journal ++ [row] := by
  unfold journalRows
  rw [(Log.rows_append_whole_any cfg.format journal row).1, Log.endLine_ended ended]

/-- What `MarkedRunning` says holds while no row of the invocation could not be written. -/
theorem markedRunning_keeps (cfg : PipelineConfig) (U : List Key) :
    FilesKeep cfg U fun seen journal inflight failed unbegun =>
      failed = [] → MarkedRunning cfg seen journal inflight unbegun := by
  intro env s event seen _ marked whole
  cases event with
  | start task attempt running slots =>
    obtain ⟨journal, failed, others, started⟩ := handle_start cfg env s task attempt running slots
    rw [failed] at whole
    obtain ⟨tail, marked⟩ := marked whole
    rw [journal]
    refine ⟨tail, fun key runs begun => ?_⟩
    simp only [attemptIn, Bool.or_eq_true, beq_iff_eq] at runs
    by_cases same : task.key = key
    · subst same
      rcases started with ⟨inflight, _⟩ | ⟨_, unbegun⟩
      · rw [inflight]
        exact ⟨_, List.mem_cons_self, Nat.le_refl _, fun row held => by simp at held⟩
      · rw [unbegun] at begun
        cases begun
    · rw [others key fun eq => same eq.symm] at begun
      obtain ⟨n, mem, le, none⟩ := marked key (runs.resolve_left same) begun
      refine ⟨n, ?_, le, none⟩
      rcases started with ⟨inflight, _⟩ | ⟨inflight, _⟩ <;> rw [inflight]
      · exact List.mem_cons_of_mem _ (List.mem_filter.mpr ⟨mem, by simpa using fun eq => same eq.symm⟩)
      · exact mem
  | result r attempt =>
    obtain ⟨journal, inflight, failed⟩ := handle_result cfg env s r attempt
    rw [failed] at whole
    split at whole
    · rename_i appended
      obtain ⟨tail, running⟩ := marked whole
      rw [journal, inflight]
      have rows := journalRows_record cfg s.journal (s.rowOf cfg env r) tail
      refine ⟨journalRows_whole_ended cfg.format s.journal _ appended, fun key runs begun => ?_⟩
      simp only [attemptIn, Bool.and_eq_true, bne_iff_ne, ne_eq] at runs
      obtain ⟨n, mem, le, none⟩ := running key runs.2 begun
      rw [Log.append_enough s.journal _ appended, rows]
      refine ⟨n, mem, by rw [List.length_append]; omega, fun row held => ?_⟩
      rcases mem_drop_append le _ held with old | new
      · exact none row old
      · simp only [List.mem_singleton] at new
        rw [new]
        exact runs.1
    · simp [failedWith] at whole
  | ended r attempt =>
    obtain ⟨journal, inflight, failed⟩ := handle_ended cfg env s r attempt
    rw [failed] at whole
    obtain ⟨tail, marked⟩ := marked whole
    rw [journal, inflight]
    refine ⟨tail, fun key runs begun => ?_⟩
    simp only [attemptIn, Bool.and_eq_true, bne_iff_ne, ne_eq] at runs
    obtain ⟨n, mem, le, none⟩ := marked key runs.2 begun
    refine ⟨n, ?_, le, none⟩
    split
    · exact mem
    · exact List.mem_filter.mpr ⟨mem, by simpa using fun eq => runs.1 eq.symm⟩
  | deferred task cause =>
    obtain ⟨journal, inflight, failed⟩ := handle_deferred cfg env s task cause
    rw [failed] at whole
    obtain ⟨tail, marked⟩ := marked whole
    rw [journal, inflight]
    refine ⟨tail, fun key runs begun => ?_⟩
    simp only [attemptIn, Bool.and_eq_true, bne_iff_ne, ne_eq] at runs
    obtain ⟨n, mem, le, none⟩ := marked key runs.2 begun
    refine ⟨n, ?_, le, none⟩
    split
    · exact mem
    · exact List.mem_filter.mpr ⟨mem, by simpa using fun eq => runs.1 eq.symm⟩
  | queued task => exact marked whole
  | duplicateKeyRefused task => exact marked whole
  | retry task stop waitS => exact marked whole
  | throttle task slots => exact marked whole
  | finished r => exact marked whole
  | continued task attempt running slots => exact marked whole
  | asked task number =>
    rw [handle_asked] at whole ⊢
    exact marked whole

/-- In every state an invocation reaches, what `JournalKept` says of the queue's log. -/
theorem Reachable.journalKept {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) : JournalKept cfg s.queue.log s.journal s.inflight s.failed (s.unbegun cfg) := by
  refine h.files (journalKept_keeps cfg _) ⟨fun _ => h.began_tail, fun row held => ?_, fun _ runs => by
    simp [attemptIn] at runs⟩
  rw [Log.endLine_ended h.began_tail, List.drop_length] at held
  cases held

/-- In every state an invocation reaches, the log shows an attempt going on of the key of every
task that runs, and of every queued task whose attempt goes on while it waits for an answer
(`Reachable.attempts_logged` of the queue). -/
theorem Reachable.attempt_logged {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) {e : QueueEntry}
    (held : e ∈ s.queue.running ∨ (e ∈ s.queue.queued ∧ e.question.isSome = true)) :
    attemptIn e.task.key s.queue.log = true := by
  rcases held with mem | ⟨mem, asks⟩
  · exact h.components.queue.attempts_logged.running e mem
  · exact h.components.queue.attempts_logged.queued e mem asks

/-- In every state an invocation reaches, of every key of a task that runs or waits, queued, for
an answer with its attempt going on, whose life of emitted rows began or whose kind emits none
(`unbegun`), the markers hold one, at a place no later than the rows the journal reads, from
which on the journal holds no row of the key once its line with no end is ended, unless a row of
the key could not be written in the invocation (`rowFailed`). A task whose life could not begin
does not start, and writes no marker. -/
theorem Reachable.marked_running {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) :
    ∀ e, (e ∈ s.queue.running ∨ (e ∈ s.queue.queued ∧ e.question.isSome = true)) →
      s.unbegun cfg e.task.key = false →
      ∃ n, (e.task.key, n) ∈ s.inflight ∧ n ≤ (journalRows cfg.format s.journal).length
        ∧ ((∀ row ∈ (journalRows cfg.format s.journal.endLine).drop n, row.key ≠ e.task.key)
          ∨ s.rowFailed e.task.key = true) :=
  fun _ held begun => h.journalKept.running _ (h.attempt_logged held) begun

/-- In every state an invocation reaches in which no journal row could not be written, the
journal's last line is ended, and of every key of a task that runs, whose life of emitted rows
began or whose kind emits none, the markers hold one, at a place no later than the rows the
journal reads, from which on the journal holds no row of the key.

Without the hypothesis this is false. An attempt of a task ends with a stop the queue retries,
and the append of its row fails after every byte of the row but the newline reached the disk.
The queue starts the task again, and the start marks the rows the journal reads, which do not
count that line. Then the row of another task is appended whole, and its newline ends the line:
the journal reads the earlier attempt's row after the marker of the task that runs. That row is
of a result the queue retried, which is not ok (`Reachable.revived`, `Reachable.retried_failed`),
so a resume does not skip the task on it (`Reachable.running_not_skipped`). -/
theorem Reachable.marked {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (whole : s.failed = []) :
    s.journal.tail = []
      ∧ ∀ e ∈ s.queue.running, s.unbegun cfg e.task.key = false →
        ∃ n, (e.task.key, n) ∈ s.inflight ∧ n ≤ (journalRows cfg.format s.journal).length
          ∧ ∀ row ∈ (journalRows cfg.format s.journal).drop n, row.key ≠ e.task.key := by
  have tail := h.journalKept.tail whole
  refine ⟨tail, fun e mem begun => ?_⟩
  obtain ⟨n, marked, le, none⟩ := h.marked_running e (.inl mem) begun
  refine ⟨n, marked, le, ?_⟩
  rcases none with none | failed
  · rw [Log.endLine_ended tail] at none
    exact none
  · simp [rowFailed, whole] at failed

/-- The markers hold one marker of each key, a document for each. -/
theorem markersOnce_keeps (cfg : PipelineConfig) (U : List Key) :
    FilesKeep cfg U fun _ _ inflight _ _ => (inflight.map (·.1)).Nodup := by
  intro env s event seen _ once
  cases event with
  | start task attempt running slots =>
    rcases (handle_start cfg env s task attempt running slots).2.2.2 with ⟨inflight, _⟩ | ⟨inflight, _⟩
    · rw [inflight, List.map_cons, List.nodup_cons]
      refine ⟨fun mem => ?_, once.sublist (List.Sublist.map _ List.filter_sublist)⟩
      obtain ⟨marker, held, its⟩ := List.mem_map.mp mem
      have := (List.mem_filter.mp held).2
      simp [its] at this
    · rw [inflight]
      exact once
  | ended r attempt =>
    rw [(handle_ended cfg env s r attempt).2.1]
    split
    · exact once
    · exact once.sublist (List.Sublist.map _ List.filter_sublist)
  | deferred task cause =>
    rw [(handle_deferred cfg env s task cause).2.1]
    split
    · exact once
    · exact once.sublist (List.Sublist.map _ List.filter_sublist)
  | asked task number => rw [handle_asked]; exact once
  | _ => exact once

/-- In every state a run reaches, the markers hold one marker of each key. -/
theorem Reachable.markersOnce {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) : (s.inflight.map (·.1)).Nodup := by
  induction h with
  | start => exact List.nodup_nil
  | called env call decl unit asked after params _ reached _ _ ih =>
    exact (markersOnce_keeps cfg _).taskCall (Q := fun _ _ inflight _ _ => (inflight.map (·.1)).Nodup) env
      reached.unfinished_began ih call decl unit asked after params
  | refused env call decl unit asked after params _ reached _ ih =>
    exact (markersOnce_keeps cfg _).taskCall (Q := fun _ _ inflight _ _ => (inflight.map (·.1)).Nodup) env
      reached.unfinished_began ih call decl unit asked after params
  | pass env reached ih =>
    exact (markersOnce_keeps cfg _).withQueue (Q := fun _ _ inflight _ _ => (inflight.map (·.1)).Nodup) env
      reached.unfinished_began ih (pass_suffix _ _ _ _)
  | done env _ _ _ reached _ _ _ _ _ _ ih =>
    exact (markersOnce_keeps cfg _).withQueue (Q := fun _ _ inflight _ _ => (inflight.map (·.1)).Nodup) env
      reached.unfinished_began ih (done_suffix _ _ _ _ _ _ _)
  | giveUp env reached ih =>
    exact (markersOnce_keeps cfg _).withQueue (Q := fun _ _ inflight _ _ => (inflight.map (·.1)).Nodup) env
      reached.unfinished_began ih (giveUp_suffix _ _)
  | take _ _ _ _ _ _ ih => exact ih
  | ask _ _ _ _ _ ih => exact ih
  | emit _ _ _ _ _ _ ih => exact ih
  | poll key _ _ _ ih =>
    unfold PipelineState.poll
    split
    · exact ih
    · split
      · exact ih
      · exact ih
  | reserve _ _ _ _ ih => exact ih
  | stop _ ih => exact ih
  | settle _ _ _ _ ih => exact ih
  | personNotice _ _ _ ih => exact ih
  | notify key id text _ ih => rcases notify_cases cfg _ key id text with is | is <;> rw [is] <;> exact ih
  | resume _ _ _ _ _ ih => exact ih.sublist (List.Sublist.map _ List.filter_sublist)
  | create env _ reached _ ih =>
    exact (markersOnce_keeps cfg _).drive (Q := fun _ _ inflight _ _ => (inflight.map (·.1)).Nodup) env
      reached.unfinished_began ih _ _
  | wait env _ _ reached _ ih =>
    exact (markersOnce_keeps cfg _).drive (Q := fun _ _ inflight _ _ => (inflight.map (·.1)).Nodup) env
      reached.unfinished_began ih _ _
  | iterate env _ _ reached _ ih =>
    exact (markersOnce_keeps cfg _).drive (Q := fun _ _ inflight _ _ => (inflight.map (·.1)).Nodup) env
      reached.unfinished_began ih _ _
  | iterateAsks env _ _ reached _ ih =>
    exact (markersOnce_keeps cfg _).drive (Q := fun _ _ inflight _ _ => (inflight.map (·.1)).Nodup) env
      reached.unfinished_began ih _ _
  | arrivals env _ _ reached _ ih =>
    exact (markersOnce_keeps cfg _).drive (Q := fun _ _ inflight _ _ => (inflight.map (·.1)).Nodup) env
      reached.unfinished_began ih _ _
  | addSource env _ _ reached _ ih =>
    exact (markersOnce_keeps cfg _).drive (Q := fun _ _ inflight _ _ => (inflight.map (·.1)).Nodup) env
      reached.unfinished_began ih _ _
  | started env _ reached _ ih =>
    exact (markersOnce_keeps cfg _).drive (Q := fun _ _ inflight _ _ => (inflight.map (·.1)).Nodup) env
      reached.unfinished_began ih _ _
  | question _ _ _ _ _ _ _ ih => exact ih
  | @pollAsk _ _ s key written _ _ _ ih => rw [(pollAsk_step cfg s key written).shape]; exact ih
  | handAnswer _ _ _ _ _ _ _ ih => exact ih
  | @answer _ _ s key number text _ ih => rw [(answer_step cfg s key number text).shape]; exact ih
  | @closeAsked _ _ s env ready now lost _ ih => rw [(closeAsked_step cfg s env ready now lost).shape]; exact ih
  | readNotices _ _ ih => exact ih
  | awaitOutcome _ _ _ _ reached _ _ ih =>
    exact (markersOnce_keeps cfg _).drive (Q := fun _ _ inflight _ _ => (inflight.map (·.1)).Nodup) _
      reached.unfinished_began ih _ _
  | cancelTask env key reason reached _ ih =>
    exact (markersOnce_keeps cfg _).cancelTask (Q := fun _ _ inflight _ _ => (inflight.map (·.1)).Nodup) env
      reached.unfinished_began ih key reason
  | @deadline _ _ s env call seconds inside reached ih =>
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact (markersOnce_keeps cfg _).drive (Q := fun _ _ inflight _ _ => (inflight.map (·.1)).Nodup) _
        reached.unfinished_began ih _ _
  | _ =>
    rename_i reached ih
    exact (markersOnce_keeps cfg _).drive (Q := fun _ _ inflight _ _ => (inflight.map (·.1)).Nodup) _
      reached.unfinished_began ih _ _

/-! ## The rows of the key of a running task after its marker -/

/-- Whether `row` is the row of a result that the queue's log `seen` tells of: of the result's
key, ok as the result is, and with its stop (`recordAttempt`). -/
def RowOfResult (seen : List QueueEvent) (row : JournalRow) : Prop :=
  ∃ r a, QueueEvent.result r a ∈ seen ∧ r.task.key = row.key ∧ r.ok = row.ok ∧ r.stop = row.stop

theorem RowOfResult.cons {seen : List QueueEvent} {row : JournalRow} (h : RowOfResult seen row) (event : QueueEvent) :
    RowOfResult (event :: seen) row := by
  obtain ⟨r, a, mem, rest⟩ := h
  exact ⟨r, a, List.mem_cons_of_mem _ mem, rest⟩

/-- What holds of the rows of results whose append failed, given the events of the queue the
run handled (`seen`). The row that ending the journal's line with no end would add is the row of
a result `seen` tells of, of a key a row of which could not be written. And of every key the log
`seen` shows an attempt of going on (`attemptIn`) whose life began, or whose kind emits no rows,
the markers hold one, at a place no later than the rows the journal reads, from which on every row of the key that the
journal reads once its line is ended is such a row: the task's marker was written while that row
was the journal's line with no end, and a later append of another key's row ended the line. -/
structure JournalRevived (cfg : PipelineConfig) (seen : List QueueEvent) (journal : Log) (inflight : List (Key × Nat))
    (failed : List (Key × Option Nat)) (unbegun : Key → Bool) : Prop where
  cut : ∀ row ∈ (journalRows cfg.format journal.endLine).drop (journalRows cfg.format journal).length,
    RowOfResult seen row ∧ failed.any (·.1 == row.key) = true
  running : ∀ key, attemptIn key seen = true → unbegun key = false →
    ∃ n, (key, n) ∈ inflight ∧ n ≤ (journalRows cfg.format journal).length
      ∧ ∀ row ∈ (journalRows cfg.format journal.endLine).drop n, row.key = key →
        RowOfResult seen row ∧ failed.any (·.1 == key) = true

theorem journalRevived_keeps (cfg : PipelineConfig) (U : List Key) : FilesKeep cfg U (JournalRevived cfg) := by
  intro env s event seen _ kept
  have quiet : ∀ key, attemptIn key seen = true → s.unbegun cfg key = false →
      ∃ n, (key, n) ∈ s.inflight ∧ n ≤ (journalRows cfg.format s.journal).length
        ∧ ∀ row ∈ (journalRows cfg.format s.journal.endLine).drop n, row.key = key →
          RowOfResult (event :: seen) row ∧ s.failed.any (·.1 == key) = true :=
    fun key runs begun => (kept.running key runs begun).imp fun _ ⟨mem, le, rows⟩ =>
      ⟨mem, le, fun row held its => (rows row held its).imp_left (·.cons event)⟩
  have cut : ∀ row ∈ (journalRows cfg.format s.journal.endLine).drop (journalRows cfg.format s.journal).length,
      RowOfResult (event :: seen) row ∧ s.failed.any (·.1 == row.key) = true :=
    fun row held => (kept.cut row held).imp_left (·.cons event)
  cases event with
  | start task attempt running slots =>
    obtain ⟨journal, failed, others, marked⟩ := handle_start cfg env s task attempt running slots
    rw [journal, failed]
    refine ⟨cut, fun key runs begun => ?_⟩
    simp only [attemptIn, Bool.or_eq_true, beq_iff_eq] at runs
    by_cases same : task.key = key
    · subst same
      rcases marked with ⟨inflight, _⟩ | ⟨_, unbegun⟩
      · rw [inflight]
        refine ⟨_, List.mem_cons_self, Nat.le_refl _, fun row held its => ?_⟩
        obtain ⟨of, rowFailed⟩ := cut row held
        rw [its] at rowFailed
        exact ⟨of, rowFailed⟩
      · rw [unbegun] at begun
        cases begun
    · rw [others key fun eq => same eq.symm] at begun
      obtain ⟨n, mem, le, rows⟩ := quiet key (runs.resolve_left same) begun
      refine ⟨n, ?_, le, rows⟩
      rcases marked with ⟨inflight, _⟩ | ⟨inflight, _⟩ <;> rw [inflight]
      · exact List.mem_cons_of_mem _ (List.mem_filter.mpr ⟨mem, by simpa using fun eq => same eq.symm⟩)
      · exact mem
  | result r attempt =>
    obtain ⟨journal, inflight, failed⟩ := handle_result cfg env s r attempt
    rw [journal, inflight, failed]
    have grew := (journalRows_append_prefix cfg.format s.journal (s.rowOf cfg env r) env.written).length_le
    have more : ∀ key, s.failed.any (·.1 == key) = true →
        (if (s.journal.data [cfg.format.render (s.rowOf cfg env r)]).length ≤ env.written then s.failed
          else s.failedWith r.task.key).any (·.1 == key) = true := by
      intro key had
      split
      · exact had
      · simp only [failedWith, List.any_cons, had, Bool.or_true]
    have own : RowOfResult (.result r attempt :: seen) (s.rowOf cfg env r) :=
      ⟨r, attempt, List.mem_cons_self, rfl, rfl, rfl⟩
    refine ⟨fun row held => ?_, fun key runs begun => ?_⟩
    · by_cases whole : (s.journal.data [cfg.format.render (s.rowOf cfg env r)]).length ≤ env.written
      · have ended := journalRows_whole_ended cfg.format s.journal (s.rowOf cfg env r) whole
        rw [Log.endLine_ended ended, List.drop_length] at held
        cases held
      · simp only [whole, ↓reduceIte]
        rcases endLine_drop_append cfg.format s.journal (s.rowOf cfg env r) env.written row held with old | new
        · obtain ⟨of, had⟩ := cut row old
          exact ⟨of, by simp only [failedWith, List.any_cons, had, Bool.or_true]⟩
        · rw [new]
          exact ⟨own, by simp [failedWith, PipelineState.rowOf, recordAttempt]⟩
    · simp only [attemptIn, Bool.and_eq_true, bne_iff_ne, ne_eq] at runs
      obtain ⟨n, mem, le, rows⟩ := quiet key runs.2 begun
      refine ⟨n, mem, Nat.le_trans le grew, fun row held its => ?_⟩
      rw [journalRows_endLine_append] at held
      rcases mem_drop_append (Nat.le_trans le (journalRows_endLine_prefix cfg.format s.journal).length_le) _ held
        with old | new
      · exact (rows row old its).imp_right (more key)
      · unfold reachedRow at new
        split at new
        · simp only [List.mem_singleton] at new
          rw [new] at its
          exact absurd its runs.1
        · cases new
  | ended r attempt =>
    obtain ⟨journal, inflight, failed⟩ := handle_ended cfg env s r attempt
    rw [journal, inflight, failed]
    refine ⟨cut, fun key runs begun => ?_⟩
    simp only [attemptIn, Bool.and_eq_true, bne_iff_ne, ne_eq] at runs
    obtain ⟨n, mem, le, rows⟩ := quiet key runs.2 begun
    refine ⟨n, ?_, le, rows⟩
    split
    · exact mem
    · exact List.mem_filter.mpr ⟨mem, by simpa using fun eq => runs.1 eq.symm⟩
  | deferred task cause =>
    obtain ⟨journal, inflight, failed⟩ := handle_deferred cfg env s task cause
    rw [journal, inflight, failed]
    refine ⟨cut, fun key runs begun => ?_⟩
    simp only [attemptIn, Bool.and_eq_true, bne_iff_ne, ne_eq] at runs
    obtain ⟨n, mem, le, rows⟩ := quiet key runs.2 begun
    refine ⟨n, ?_, le, rows⟩
    split
    · exact mem
    · exact List.mem_filter.mpr ⟨mem, by simpa using fun eq => runs.1 eq.symm⟩
  | queued task => exact ⟨cut, fun key runs => quiet key runs⟩
  | duplicateKeyRefused task => exact ⟨cut, fun key runs => quiet key runs⟩
  | retry task stop waitS => exact ⟨cut, fun key runs => quiet key runs⟩
  | throttle task slots => exact ⟨cut, fun key runs => quiet key runs⟩
  | finished r => exact ⟨cut, fun key runs => quiet key runs⟩
  | continued task attempt running slots => exact ⟨cut, fun key runs => quiet key runs⟩
  | asked task number =>
    rw [handle_asked]
    exact ⟨cut, fun key runs => quiet key runs⟩

/-- In every state an invocation reaches, of every key of a task that runs or waits, queued, for
an answer with its attempt going on, whose life of emitted rows began or whose kind emits none,
the markers hold one, at a place no later than the rows the journal reads, from which on every
row of the key that the journal reads once its line
with no end is ended is the row of a result of the key that the queue reported in the
invocation, ok as that result is, and a row of the key could not be written in the invocation.
Such a row is one whose append failed after every byte of it but the newline reached the disk,
before the task started again; the start marked the rows the journal read then, which do not
count that line, and a later append of another key's row ended it. -/
theorem Reachable.revived {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) :
    ∀ e, (e ∈ s.queue.running ∨ (e ∈ s.queue.queued ∧ e.question.isSome = true)) →
      s.unbegun cfg e.task.key = false →
      ∃ n, (e.task.key, n) ∈ s.inflight ∧ n ≤ (journalRows cfg.format s.journal).length
        ∧ ∀ row ∈ (journalRows cfg.format s.journal.endLine).drop n, row.key = e.task.key →
          s.rowFailed e.task.key = true
            ∧ ∃ r a, QueueEvent.result r a ∈ s.queue.log ∧ r.task.key = e.task.key ∧ r.ok = row.ok
              ∧ r.stop = row.stop := by
  have kept : JournalRevived cfg s.queue.log s.journal s.inflight s.failed (s.unbegun cfg) := by
    refine h.files (journalRevived_keeps cfg _) ⟨fun row held => ?_, fun _ runs => by simp [attemptIn] at runs⟩
    rw [Log.endLine_ended h.began_tail, List.drop_length] at held
    cases held
  intro e held begun
  obtain ⟨n, marked, le, rows⟩ := kept.running e.task.key (h.attempt_logged held) begun
  refine ⟨n, marked, le, fun row held its => ?_⟩
  obtain ⟨⟨r, a, told, rkey, rok, rstop⟩, failed⟩ := rows row held its
  exact ⟨failed, r, a, told, rkey.trans its, rok, rstop⟩

/-! ## What a resume reads -/

/-- The row the run was appending as an invocation ended, when every byte of it reached the
disk, its newline perhaps not, with the newline before it that ended a line with no end; none
else. -/
def appendedRows (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) : Option TaskResult → List JournalRow
  | none => []
  | some r => reachedRow cfg.format s.journal (s.rowOf cfg env r) env.written

/-- The rows a resume reads: those the journal reads once its line with no end is ended, and the
row the run was appending, when every byte of it reached the disk, its newline perhaps not,
which the resume ends; then the rows it writes of the cut attempts of cancelled tasks (`cutCancels`). -/
theorem resume_rows (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (appending : Option TaskResult) {taken : Bool} :
    journalRows cfg.format (s.resume cfg env appending taken).journal
      = journalRows cfg.format s.journal.endLine ++ appendedRows cfg env s appending
        ++ (s.cutsOf cfg env appending taken).map (s.cutRowOf cfg env) := by
  have before : journalRows cfg.format
      (s.journal.append (appending.map fun r => cfg.format.render (s.rowOf cfg env r)).toList env.written).endLine
      = journalRows cfg.format s.journal.endLine ++ appendedRows cfg env s appending := by
    cases appending with
    | none =>
      show journalRows cfg.format (s.journal.append [] env.written).endLine = _
      simp [Log.append, appendedRows]
    | some r => exact journalRows_endLine_append cfg.format s.journal _ env.written
  show journalRows cfg.format (Log.changeRows cfg.format _ fun rows =>
    rows ++ (s.cutsOf cfg env appending taken).map (s.cutRowOf cfg env)) = _
  unfold journalRows
  rw [Log.changeRows_rows cfg.format _ (Log.endLine_tail _)
    (fun rows => rows ++ (s.cutsOf cfg env appending taken).map (s.cutRowOf cfg env)) (List.prefix_append _ _)]
  unfold journalRows at before
  rw [before]

/-- The row the run was appending is read only when the bytes of it reached the disk. -/
theorem appendedRows_short (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (r : TaskResult)
    (short : env.written < (cfg.format.render (s.rowOf cfg env r)).length) : appendedRows cfg env s (some r) = [] := by
  simp only [appendedRows, reachedRow]
  have : ¬ (s.journal.data [cfg.format.render (s.rowOf cfg env r)]).length ≤ env.written + 1 := by
    simp only [Log.data, List.flatMap_cons, List.flatMap_nil, List.append_nil, List.length_append, List.length_cons,
      List.length_nil]
    split <;> simp <;> omega
  simp [this]

/-- The places the markers hold are no later than the rows the journal reads. -/
theorem markersBelow_keeps (cfg : PipelineConfig) (U : List Key) :
    FilesKeep cfg U fun _ journal inflight _ _ => ∀ m ∈ inflight, m.2 ≤ (journalRows cfg.format journal).length := by
  intro env s event seen _ below
  cases event with
  | start task attempt running slots =>
    obtain ⟨journal, _, _, marked⟩ := handle_start cfg env s task attempt running slots
    rw [journal]
    rcases marked with ⟨inflight, _⟩ | ⟨inflight, _⟩ <;> rw [inflight]
    · intro m held
      rcases List.mem_cons.mp held with rfl | old
      · exact Nat.le_refl _
      · exact below m (List.mem_filter.mp old).1
    · exact below
  | result r attempt =>
    obtain ⟨journal, inflight, _⟩ := handle_result cfg env s r attempt
    rw [journal, inflight]
    have grew := (journalRows_append_prefix cfg.format s.journal (s.rowOf cfg env r) env.written).length_le
    exact fun m held => Nat.le_trans (below m held) grew
  | ended r attempt =>
    obtain ⟨journal, inflight, _⟩ := handle_ended cfg env s r attempt
    rw [journal, inflight]
    intro m held
    split at held
    · exact below m held
    · exact below m (List.mem_filter.mp held).1
  | deferred task cause =>
    obtain ⟨journal, inflight, _⟩ := handle_deferred cfg env s task cause
    rw [journal, inflight]
    intro m held
    split at held
    · exact below m held
    · exact below m (List.mem_filter.mp held).1
  | asked task number => rw [handle_asked]; exact below
  | _ => exact below

/-- In every state a run reaches, the places the markers hold are no later than the rows the
journal reads: a start writes its marker at the rows the journal reads then, the journal's rows
only grow, and a resume keeps some of the markers and reads the rows the journal read before,
and perhaps one more. -/
theorem Reachable.markers_below {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) :
    ∀ m ∈ s.inflight, m.2 ≤ (journalRows cfg.format s.journal).length := by
  induction h with
  | start => intro _ mem; cases mem
  | called env call decl unit asked after params _ reached _ _ ih =>
    exact (markersBelow_keeps cfg _).taskCall
      (Q := fun _ journal inflight _ _ => ∀ m ∈ inflight, m.2 ≤ (journalRows cfg.format journal).length) env
      reached.unfinished_began ih call decl unit asked after params
  | refused env call decl unit asked after params _ reached _ ih =>
    exact (markersBelow_keeps cfg _).taskCall
      (Q := fun _ journal inflight _ _ => ∀ m ∈ inflight, m.2 ≤ (journalRows cfg.format journal).length) env
      reached.unfinished_began ih call decl unit asked after params
  | pass env reached ih =>
    exact (markersBelow_keeps cfg _).withQueue
      (Q := fun _ journal inflight _ _ => ∀ m ∈ inflight, m.2 ≤ (journalRows cfg.format journal).length) env
      reached.unfinished_began ih (pass_suffix _ _ _ _)
  | done env _ _ _ reached _ _ _ _ _ _ ih =>
    exact (markersBelow_keeps cfg _).withQueue
      (Q := fun _ journal inflight _ _ => ∀ m ∈ inflight, m.2 ≤ (journalRows cfg.format journal).length) env
      reached.unfinished_began ih (done_suffix _ _ _ _ _ _ _)
  | giveUp env reached ih =>
    exact (markersBelow_keeps cfg _).withQueue
      (Q := fun _ journal inflight _ _ => ∀ m ∈ inflight, m.2 ≤ (journalRows cfg.format journal).length) env
      reached.unfinished_began ih (giveUp_suffix _ _)
  | take _ _ _ _ _ _ ih => exact ih
  | ask _ _ _ _ _ ih => exact ih
  | emit _ _ _ _ _ _ ih => exact ih
  | poll key _ _ _ ih =>
    unfold PipelineState.poll
    split
    · exact ih
    · split
      · exact ih
      · exact ih
  | reserve _ _ _ _ ih => exact ih
  | stop _ ih => exact ih
  | settle _ _ _ _ ih => exact ih
  | personNotice _ _ _ ih => exact ih
  | notify key id text _ ih => rcases notify_cases cfg _ key id text with is | is <;> rw [is] <;> exact ih
  | @resume _ _ s taken env appending _ _ _ ih =>
    intro m held
    have grown : (journalRows cfg.format s.journal).length
        ≤ (journalRows cfg.format (s.resume cfg env appending taken).journal).length := by
      rw [resume_rows, List.length_append, List.length_append]
      have := (journalRows_endLine_prefix cfg.format s.journal).length_le
      omega
    exact Nat.le_trans (ih m (List.mem_filter.mp held).1) grown
  | create env _ reached _ ih =>
    exact (markersBelow_keeps cfg _).drive
      (Q := fun _ journal inflight _ _ => ∀ m ∈ inflight, m.2 ≤ (journalRows cfg.format journal).length) env
      reached.unfinished_began ih _ _
  | wait env _ _ reached _ ih =>
    exact (markersBelow_keeps cfg _).drive
      (Q := fun _ journal inflight _ _ => ∀ m ∈ inflight, m.2 ≤ (journalRows cfg.format journal).length) env
      reached.unfinished_began ih _ _
  | iterate env _ _ reached _ ih =>
    exact (markersBelow_keeps cfg _).drive
      (Q := fun _ journal inflight _ _ => ∀ m ∈ inflight, m.2 ≤ (journalRows cfg.format journal).length) env
      reached.unfinished_began ih _ _
  | iterateAsks env _ _ reached _ ih =>
    exact (markersBelow_keeps cfg _).drive
      (Q := fun _ journal inflight _ _ => ∀ m ∈ inflight, m.2 ≤ (journalRows cfg.format journal).length) env
      reached.unfinished_began ih _ _
  | arrivals env _ _ reached _ ih =>
    exact (markersBelow_keeps cfg _).drive
      (Q := fun _ journal inflight _ _ => ∀ m ∈ inflight, m.2 ≤ (journalRows cfg.format journal).length) env
      reached.unfinished_began ih _ _
  | addSource env _ _ reached _ ih =>
    exact (markersBelow_keeps cfg _).drive
      (Q := fun _ journal inflight _ _ => ∀ m ∈ inflight, m.2 ≤ (journalRows cfg.format journal).length) env
      reached.unfinished_began ih _ _
  | started env _ reached _ ih =>
    exact (markersBelow_keeps cfg _).drive
      (Q := fun _ journal inflight _ _ => ∀ m ∈ inflight, m.2 ≤ (journalRows cfg.format journal).length) env
      reached.unfinished_began ih _ _
  | question _ _ _ _ _ _ _ ih => exact ih
  | @pollAsk _ _ s key written _ _ _ ih => rw [(pollAsk_step cfg s key written).shape]; exact ih
  | handAnswer _ _ _ _ _ _ _ ih => exact ih
  | @answer _ _ s key number text _ ih => rw [(answer_step cfg s key number text).shape]; exact ih
  | @closeAsked _ _ s env ready now lost _ ih => rw [(closeAsked_step cfg s env ready now lost).shape]; exact ih
  | readNotices _ _ ih => exact ih
  | awaitOutcome _ _ _ _ reached _ _ ih =>
    exact (markersBelow_keeps cfg _).drive
      (Q := fun _ journal inflight _ _ => ∀ m ∈ inflight, m.2 ≤ (journalRows cfg.format journal).length) _
      reached.unfinished_began ih _ _
  | cancelTask env key reason reached _ ih =>
    exact (markersBelow_keeps cfg _).cancelTask
      (Q := fun _ journal inflight _ _ => ∀ m ∈ inflight, m.2 ≤ (journalRows cfg.format journal).length) env
      reached.unfinished_began ih key reason
  | @deadline _ _ s env call seconds inside reached ih =>
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact (markersBelow_keeps cfg _).drive
        (Q := fun _ journal inflight _ _ => ∀ m ∈ inflight, m.2 ≤ (journalRows cfg.format journal).length) _
        reached.unfinished_began ih _ _
  | _ =>
    rename_i reached ih
    exact (markersBelow_keeps cfg _).drive
      (Q := fun _ journal inflight _ _ => ∀ m ∈ inflight, m.2 ≤ (journalRows cfg.format journal).length) _
      reached.unfinished_began ih _ _

/-- A marker as a resume reads it, of one the run left. -/
theorem mem_markersRead {env : PipelineEnv} {rows : List JournalRow} {markers : List (Key × Nat)}
    {read : Key × Nat} : read ∈ markersRead env rows markers ↔
      ∃ marker ∈ markers, readMarker rows marker (!env.markerUnread marker.1) = some read :=
  List.mem_filterMap

/-- A marker read is of its marker's key. -/
theorem readMarker_key {rows : List JournalRow} {marker read : Key × Nat} {reads : Bool}
    (is : readMarker rows marker reads = some read) : read.1 = marker.1 := by
  unfold readMarker at is
  split at is
  · cases is; rfl
  · split at is
    · cases is; rfl
    · cases is

/-- Every key whose task runs as an invocation ends, or waits, queued, for an answer with its
attempt going on, whose life of emitted rows began or whose kind emits none (`unbegun`), when no
journal row of the key could not be written in the invocation, is one the resume names as cut (`unfinishedKeys`), so that it is not skipped
(`unfinished_not_skipped`), or one of which the journal the resume reads holds no row: unless
the run was appending the row of that task's attempt, every byte of it reached the disk, and the
task's marker reads. A task whose life could not begin did not start, and wrote no marker.

Without the hypothesis this is false. An attempt of a task ends with a stop the queue retries,
and the append of its row fails after every byte of the row but the newline reached the disk.
The queue starts the task again, and the start marks the rows the journal reads, which do not
count that line. The row of another task is appended whole, and its newline ends the line, so
the journal reads the earlier attempt's row after the marker. A power loss follows while the
task runs: the resume finds that row after the marker, does not name the key as cut, and reads a
row of the key. The row is of a result the queue retried, which is not ok, so the resume does not
skip the task on it either (`Reachable.running_not_skipped`), with no hypothesis on the rows
that could not be written. -/
theorem Reachable.running_unfinished {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s)
    (env : PipelineEnv) (appending : Option TaskResult) {taken : Bool} {e : QueueEntry}
    (runs : e ∈ s.queue.running ∨ (e ∈ s.queue.queued ∧ e.question.isSome = true))
    (begun : s.unbegun cfg e.task.key = false) (whole : s.rowFailed e.task.key = false)
    (cut : ∀ r, appending = some r → r.task.key = e.task.key →
      env.written < (cfg.format.render (s.rowOf cfg env r)).length ∨ env.markerUnread e.task.key = true)
    (uncancelled : ∀ c ∈ s.resumeCut cfg env appending, c.task.key ≠ e.task.key) :
    e.task.key ∈ (s.resume cfg env appending taken).unfinished
      ∨ ∀ row ∈ journalRows cfg.format (s.resume cfg env appending taken).journal, row.key ≠ e.task.key := by
  obtain ⟨n, mem, le, none⟩ := h.marked_running e runs begun
  have none : ∀ row ∈ (journalRows cfg.format s.journal.endLine).drop n, row.key ≠ e.task.key := by
    rcases none with none | failed
    · exact none
    · rw [whole] at failed; cases failed
  have below : n ≤ (journalRows cfg.format s.journal.endLine).length :=
    Nat.le_trans le (journalRows_endLine_prefix cfg.format s.journal).length_le
  have rows := resume_rows cfg env s appending (taken := taken)
  show e.task.key ∈ unfinishedKeys (journalRows cfg.format (s.resume cfg env appending taken).journal)
    (markersRead env (journalRows cfg.format (s.resume cfg env appending taken).journal) s.inflight) ∨ _
  by_cases unread : env.markerUnread e.task.key = true
  · by_cases has : (journalRows cfg.format (s.resume cfg env appending taken).journal).any (·.key == e.task.key) = true
    · left
      apply unfinishedKeys_after_every_row
      exact mem_markersRead.mpr ⟨(e.task.key, n), mem, by simp [readMarker, unread, has]⟩
    · right
      intro row held same
      exact has (List.any_eq_true.mpr ⟨row, held, by simp [same]⟩)
  · left
    refine List.mem_map.mpr ⟨(e.task.key, n), List.mem_filter.mpr ⟨mem_markersRead.mpr ⟨(e.task.key, n), mem,
      by simp [readMarker, unread]⟩, ?_⟩, rfl⟩
    simp only [Bool.not_eq_true', List.any_eq_false, beq_iff_eq]
    intro row held
    rw [rows, List.append_assoc] at held
    rcases mem_drop_append below _ held with old | new
    · exact none row old
    · rcases List.mem_append.mp new with new | cutNew
      case inr =>
        obtain ⟨c, cutC, rfl⟩ := List.mem_map.mp cutNew
        exact uncancelled c (mem_cutsOf cutC)
      cases appending with
      | none => cases new
      | some r =>
        intro same
        rcases cut r rfl (by
            simp only [appendedRows, reachedRow] at new
            split at new
            · simp only [List.mem_singleton] at new
              rw [← same, new]
              rfl
            · cases new) with short | unread'
        · rw [appendedRows_short cfg env s r short] at new
          cases new
        · exact unread unread'

/-- A key's last row, as `lastRows` keeps it, follows every place that a row of its key follows. -/
theorem lastRow_after {rows : List JournalRow} {row : JournalRow} (last : row ∈ Contraagent.lastRows rows) {n : Nat}
    (followed : ∃ other ∈ rows.drop n, other.key = row.key) : row ∈ rows.drop n := by
  obtain ⟨A, B, rfl, none⟩ := mem_lastRows last
  obtain ⟨other, held, same⟩ := followed
  by_cases le : n ≤ A.length
  · rw [List.drop_append_of_le_length le]
    exact List.mem_append_right _ List.mem_cons_self
  · rw [List.drop_append, List.drop_eq_nil_of_le (by omega), List.nil_append] at held
    obtain ⟨k, is⟩ : ∃ k, n - A.length = k + 1 := ⟨n - A.length - 1, by omega⟩
    rw [is, List.drop_succ_cons] at held
    exact absurd same (none other (List.mem_of_mem_drop held))

/-- So a resume's skip, whatever else it reads, does not skip a task of the key of a task that
ran as the invocation ended, or waited, queued, for an answer with its attempt going on, its life
begun or its kind one that emits no rows, unless the run
was appending the row of that task's attempt, every byte of it reached the disk, and the task's
marker reads; when the ids `uuid4` made in the invocation do not collide. The key is one the
resume names as cut (`unfinished_not_skipped`); or its marker does not read and the rows hold no
row of the key; or its marker reads and a row of the key follows it, and then the key's last
row, the one the skip goes by, follows it too (`lastRow_after`). That row is not the row the run
was appending, and so is one the journal held once its line with no end was ended, the row of a
result of the key the queue reported in the invocation (`Reachable.revived`). The queue runs the
task after that result, so it retried it, and the result is not ok
(`Reachable.retried_failed`), nor `cancelled` (`Reachable.retried_uncancelled`): so no row of the
key the resume reads is an ok or a `cancelled` one, by which a skip of the task would go. -/
theorem Reachable.running_unreplayable {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup)
    (env : PipelineEnv) (appending : Option TaskResult) {taken : Bool} {e : QueueEntry}
    (runs : e ∈ s.queue.running ∨ (e ∈ s.queue.queued ∧ e.question.isSome = true))
    (begun : s.unbegun cfg e.task.key = false)
    (cut : ∀ r, appending = some r → r.task.key = e.task.key →
      env.written < (cfg.format.render (s.rowOf cfg env r)).length ∨ env.markerUnread e.task.key = true)
    (task : Task) (key : task.key = e.task.key) (row : JournalRow)
    (found : (s.resume cfg env appending taken).lastRows.find? (·.key == task.key) = some row)
    (uncut : (s.resume cfg env appending taken).unfinished.contains task.key = false)
    (ok : row.ok = true ∨ (row.stop = Stop.cancelled ∧ ∀ c ∈ s.resumeCut cfg env appending, c.task.key ≠ task.key)) :
    False := by
  have isLast : row ∈ Contraagent.lastRows (journalRows cfg.format (s.resume cfg env appending taken).journal) :=
    List.mem_of_find?_eq_some found
  have rowKey : row.key = e.task.key := by
    have its := List.find?_some found
    simp only [beq_iff_eq] at its
    exact its.trans key
  have notCut : e.task.key ∉ (s.resume cfg env appending taken).unfinished := fun listed => by
    have contained : (s.resume cfg env appending taken).unfinished.contains task.key = true := by
      rw [key]; exact List.contains_iff_mem.mpr listed
    have uncut : (s.resume cfg env appending taken).unfinished.contains task.key = false := uncut
    rw [contained] at uncut
    cases uncut
  exfalso
  obtain ⟨n, mem, le, revived⟩ := h.revived e runs begun
  have rows := resume_rows cfg env s appending (taken := taken)
  apply notCut
  show e.task.key ∈ unfinishedKeys (journalRows cfg.format (s.resume cfg env appending taken).journal)
    (markersRead env (journalRows cfg.format (s.resume cfg env appending taken).journal) s.inflight)
  by_cases unread : env.markerUnread e.task.key = true
  · -- A marker that does not read is placed after every row, for the rows hold one of its key.
    apply unfinishedKeys_after_every_row
    have has : (journalRows cfg.format (s.resume cfg env appending taken).journal).any (·.key == e.task.key) = true :=
      List.any_eq_true.mpr ⟨row, lastRows_subset _ row isLast, by simp [rowKey]⟩
    exact mem_markersRead.mpr ⟨(e.task.key, n), mem, by simp [readMarker, unread, has]⟩
  · refine List.mem_map.mpr ⟨(e.task.key, n), List.mem_filter.mpr ⟨mem_markersRead.mpr ⟨(e.task.key, n), mem,
      by simp [readMarker, unread]⟩, ?_⟩, rfl⟩
    simp only [Bool.not_eq_true', List.any_eq_false, beq_iff_eq]
    intro other held same
    -- The key's last row follows the marker too.
    have after := lastRow_after isLast ⟨other, held, same.trans rowKey.symm⟩
    have below : n ≤ (journalRows cfg.format s.journal.endLine).length :=
      Nat.le_trans le (journalRows_endLine_prefix cfg.format s.journal).length_le
    rw [rows, List.append_assoc] at after
    rcases mem_drop_append below _ after with old | new
    · -- A row the journal held once its line was ended: of a result the queue retried.
      obtain ⟨_, r, a, told, rkey, rok, rstop⟩ := revived row old rowKey
      have held : e ∈ s.queue.queued ++ s.queue.running := by
        rcases runs with mem | ⟨mem, _⟩
        · exact List.mem_append_right _ mem
        · exact List.mem_append_left _ mem
      rcases ok with ok | ⟨cancelled, _⟩
      · have failed := h.retried_failed apart told held rkey.symm
        rw [rok, ok] at failed
        cases failed
      · exact h.retried_uncancelled apart told held rkey.symm (rstop.trans cancelled)
    · rcases List.mem_append.mp new with new | cutNew
      case inr =>
        -- A row the resume wrote of the cut attempt of a cancelled task: not ok, and of no key the
        -- hypothesis names.
        obtain ⟨c, cutC, rfl⟩ := List.mem_map.mp cutNew
        rcases ok with ok | ⟨_, notCut⟩
        · have notOk : (s.cutRowOf cfg env c).ok = false := rfl
          rw [notOk] at ok
          cases ok
        · exact notCut c (mem_cutsOf cutC) (rowKey.trans key.symm)
      -- Not the row the run was appending: it did not reach the disk, or the marker reads.
      cases appending with
      | none => cases new
      | some r =>
        have isRow : row = s.rowOf cfg env r := by
          simp only [appendedRows, reachedRow] at new
          split at new
          · exact List.mem_singleton.mp new
          · cases new
        rcases cut r rfl (by rw [← rowKey, isRow]; rfl) with short | unread'
        · rw [appendedRows_short cfg env s r short] at new
          cases new
        · exact unread unread'

/-- The same of the resume's skip: it does not skip such a task. -/
theorem Reachable.running_not_skipped {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup)
    (env : PipelineEnv) (appending : Option TaskResult) {taken : Bool} {e : QueueEntry}
    (runs : e ∈ s.queue.running ∨ (e ∈ s.queue.queued ∧ e.question.isSome = true))
    (begun : s.unbegun cfg e.task.key = false)
    (cut : ∀ r, appending = some r → r.task.key = e.task.key →
      env.written < (cfg.format.render (s.rowOf cfg env r)).length ∨ env.markerUnread e.task.key = true)
    (skip : ResumeEnv) (decided : ResumeState) (task : Task) (key : task.key = e.task.key) :
    (resumeSkip { skip with unfinished := (s.resume cfg env appending taken).unfinished.contains }
      (s.resume cfg env appending taken).lastRows decided task).2 = false := by
  cases skips : (resumeSkip { skip with unfinished := (s.resume cfg env appending taken).unfinished.contains }
      (s.resume cfg env appending taken).lastRows decided task).2 with
  | false => rfl
  | true =>
    obtain ⟨row, _, _, found, _, ok, _, _, _, _, uncut, _⟩ := resumeSkip_sound _ _ decided task skips
    exact (h.running_unreplayable apart env appending runs begun cut task key row found uncut (.inl ok)).elim

/-- The key of a row whose append was cut as an invocation ended, before every byte of the row
reached the disk, is one the resume names as cut, or one of which the journal the resume reads
holds no row, when no row of the key could not be written in the invocation before: the row is
of an attempt of a task that ran, its life begun or its kind one that emits no rows.

Without the hypothesis this is false, as `Reachable.running_unfinished` is: an earlier attempt
of the task, which the queue retried, left a row whose newline a later append wrote after the
task started again, so the resume finds that row after the task's marker, though the row the
power loss cut does not read. That row is not ok, so the resume does not skip the task on it
(`Reachable.running_not_skipped`). -/
theorem Reachable.appending_unfinished {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s)
    (env : PipelineEnv) {r : TaskResult} (running : ∃ e ∈ s.queue.running, r.task = e.task)
    (begun : s.unbegun cfg r.task.key = false) (whole : s.rowFailed r.task.key = false)
    (short : env.written < (cfg.format.render (s.rowOf cfg env r)).length)
    (uncancelled : ∀ c ∈ s.resumeCut cfg env (some r), c.task.key ≠ r.task.key) {taken : Bool} :
    r.task.key ∈ (s.resume cfg env (some r) taken).unfinished
      ∨ ∀ row ∈ journalRows cfg.format (s.resume cfg env (some r) taken).journal, row.key ≠ r.task.key := by
  obtain ⟨e, runs, its⟩ := running
  rw [its] at begun whole uncancelled ⊢
  refine h.running_unfinished env (some r) (.inl runs) begun whole (fun r' is _ => ?_) uncancelled
  cases is
  exact .inl short

/-- A key whose row the run was appending as an invocation ended, and reached the disk whole,
its newline perhaps not, with the newline before it that ended a line with no end, of a marker
that reads, is not one the resume names as cut: the row follows every marker of the key, for
every place a marker holds is no later than the rows the journal reads (`Reachable.markers_below`),
and the task is judged by that row (`unfinishedKeys_row`). -/
theorem Reachable.whole_row_finished {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s)
    (env : PipelineEnv) {r : TaskResult}
    (whole : (s.journal.data [cfg.format.render (s.rowOf cfg env r)]).length ≤ env.written + 1)
    (reads : env.markerUnread r.task.key = false) {taken : Bool} :
    r.task.key ∉ (s.resume cfg env (some r) taken).unfinished := by
  intro listed
  have rows := resume_rows cfg env s (some r) (taken := taken)
  obtain ⟨place, inRead, none⟩ := unfinishedKeys_row _ _ _ listed
  obtain ⟨marker, held, is⟩ := mem_markersRead.mp inRead
  have key : marker.1 = r.task.key := (readMarker_key is).symm
  have markerReads : env.markerUnread marker.1 = false := by rw [key]; exact reads
  simp only [markerReads, Bool.not_false, readMarker, ↓reduceIte, Option.some.injEq] at is
  have below : place ≤ (journalRows cfg.format s.journal.endLine).length := by
    have at_ : marker.2 = place := by rw [is]
    rw [← at_]
    exact Nat.le_trans (h.markers_below marker held) (journalRows_endLine_prefix cfg.format s.journal).length_le
  refine none (s.rowOf cfg env r) ?_ rfl
  show s.rowOf cfg env r ∈ (journalRows cfg.format (s.resume cfg env (some r) taken).journal).drop place
  rw [rows]
  simp only [appendedRows, reachedRow, whole, ↓reduceIte]
  rw [List.append_assoc, List.drop_append_of_le_length below]
  exact List.mem_append_right _ (List.mem_append_left _ List.mem_cons_self)

/-- A task that the queue skips in an invocation did not run as the invocation before it
ended, when the ids `uuid4` made in that invocation did not collide, but for an attempt whose
row the run was appending then, every byte of which reached the disk, its newline perhaps not,
of a marker that reads: every task of its key that the queue ran then is one whose life could not
begin (`unbegun`), which did not start, or that attempt. The queue's skip is the resume's
(`Reachable.skipped_accepted`), which does not skip such a key (`Reachable.running_not_skipped`),
whatever rows of it could not be written; nor does the skip of a task whose cancel the run recorded
(`cancelReplays`), which goes by an ok or `cancelled` row, as the resume's goes by an ok one
(`Reachable.running_unreplayable`), but for the cut attempt of a cancelled task, which the resume
records as `cancelled` (`cutCancels`): that task ran as the invocation ended, and is replayed. -/
theorem Reachable.skipped_unrun {cfg : PipelineConfig} {earlier : PipelineState} {drawn : List Task}
    {ended : PipelineState} (before : Reachable cfg earlier drawn ended) (apart : (drawn.map (·.id)).Nodup)
    (env : PipelineEnv) (appending : Option TaskResult) {taken : Bool}
    {ids : List Task} {s : PipelineState} (h : Reachable cfg (ended.resume cfg env appending taken) ids s)
    {result : TaskResult} (finished : QueueEvent.finished result ∈ s.queue.log) (skipped : result.stop = Stop.skipped)
    (uncancelled : ∀ c ∈ ended.resumeCut cfg env appending, c.task.key ≠ result.task.key) :
    ∀ e ∈ ended.queue.running, e.task.key = result.task.key → ended.unbegun cfg e.task.key = false →
      ∃ r, appending = some r ∧ r.task.key = result.task.key
        ∧ (cfg.format.render (ended.rowOf cfg env r)).length ≤ env.written
        ∧ env.markerUnread result.task.key = false := by
  intro e runs same begun
  obtain ⟨env', skips⟩ := h.skipped_accepted finished skipped
  refine Classical.byContradiction fun none => ?_
  have cut : ∀ r, appending = some r → r.task.key = e.task.key →
      env.written < (cfg.format.render (ended.rowOf cfg env r)).length ∨ env.markerUnread e.task.key = true := by
    intro r is key
    by_cases short : env.written < (cfg.format.render (ended.rowOf cfg env r)).length
    · exact .inl short
    · right
      cases unread : env.markerUnread e.task.key with
      | true => rfl
      | false =>
        exact absurd ⟨r, is, key.trans same, by omega, by rw [← same]; exact unread⟩ none
  obtain ⟨row, found, uncut, ok⟩ := queueEnv_skip_row s env' result.task skips
  rw [h.lastRows_began] at found
  rw [h.unfinished_began] at uncut
  exact before.running_unreplayable apart env appending (.inl runs) begun cut result.task same.symm row found uncut
    (ok.imp_right fun cancelled => ⟨cancelled, uncancelled⟩)

/-! ## The cut attempts of cancelled tasks -/

/-- As a resume begins, it records the cut attempt of each cancelled task (`cutCancels`): the journal
it reads holds, after the rows it read, the row of that attempt as the cancel, `cancelled`, naming
the life of the task's emitted rows that began in the invocation that ended, and the task's emitted
rows log has that life closed with the count of its complete rows (`Emitted.finish`). The cancel came
before the cut, so the attempt's outcome is the cancel, and from then on the key is one a resume
gives from its record (`cancelReplays`). -/
theorem resume_cut_recorded (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState)
    (appending : Option TaskResult) (ended : s.LogsEnded) (nodup : (env.emittedCut.map (·.1)).Nodup)
    {e : QueueEntry} (cut : e ∈ s.resumeCut cfg env appending) :
    s.cutRowOf cfg env e ∈ journalRows cfg.format (s.resume cfg env appending).journal
      ∧ (s.cutRowOf cfg env e).stop = Stop.cancelled
      ∧ (s.cutRowOf cfg env e).emittedLife = s.lifeOf cfg e.task.key
      ∧ (s.resume cfg env appending).emittedOf cfg e.task.key
        = Emitted.finish (s.emittedOf cfg e.task.key ++ cutRow cfg.emittedFormat env.emittedCut e.task.key) := by
  refine ⟨?_, rfl, rfl, ?_⟩
  · rw [resume_rows]
    exact List.mem_append_right _ (List.mem_map.mpr ⟨e, cut, rfl⟩)
  · rw [resume_emittedOf cfg env appending s e.task.key (ended.2 _) nodup]
    have listed : (s.cutsOf cfg env appending false).any (·.task.key == e.task.key) = true :=
      List.any_eq_true.mpr ⟨e, cut, by simp⟩
    simp only [listed, ↓reduceIte]

/-- Every invocation a resume began, began after the resume wrote the rows of the cut attempts of
cancelled tasks and closed their lives (`CutWrites`): when they cannot be written, the resume stops
with an error before it starts any task or gives flow code anything, and no invocation begins. -/
theorem Reachable.began_cut_written {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) :
    began = initial cfg ∨ ∃ (ended : PipelineState) (env : PipelineEnv) (appending : Option TaskResult) (taken : Bool),
      began = ended.resume cfg env appending taken ∧ env.cutCancelsFail = false := by
  rcases h.began_resumed with first | ⟨_, _, ended₀, env₀, appending₀, taken₀, _, _, cut₀, is⟩
  · exact .inl first
  · exact .inr ⟨ended₀, env₀, appending₀, taken₀, is, cut₀.2.2.2.2.2.2⟩

end PipelineState

/-- info: 'Contraagent.PipelineState.Reachable.running_unfinished' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.running_unfinished

/-- info: 'Contraagent.PipelineState.Reachable.revived' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.revived

/-- info: 'Contraagent.PipelineState.Reachable.running_not_skipped' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.running_not_skipped

/-- info: 'Contraagent.PipelineState.Reachable.whole_row_finished' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.whole_row_finished

/-- info: 'Contraagent.PipelineState.Reachable.skipped_unrun' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.skipped_unrun

end Contraagent
