import Contraagent.Pipeline.Pipeline.Handed
import Contraagent.Execution.Run.Skip

/-!
# The notices and the emitted rows a run reads are the rows appended whole

The notices of a task and its emitted rows are logs of the run (`Runs/Files.lean`). The run
changes each only by appending the rows that a function of its description adds
(`Log.changeRows`), every byte of them, and a reader reads the rows its complete lines hold
(`Log.rows`). So in every state a run reaches, each key's notices log and emitted rows log is a
log that appends reached from an empty file, its last line is ended, and every row its readers
read is a row an append was given, every byte of its line on disk (`Reachable.noticesRead`,
`Reachable.emittedRead`). Within an invocation, a reader reads what the description's functions
made of the rows (`noticesOf_withNotices`, `emittedOf_withEmitted`), so every theorem of the
descriptions holds of what the run reads.

A power loss may cut the last append of each log as an invocation ends. The resume ends the
line it left (`Log.endLine`), as the run's open does: a row every byte of which reached the disk
is read from then on, and the first bytes of a row are a line that is no row.

- A cut notices row is never read (`Reachable.cut_notices_unread`): the resume reads the rows the
  log held before the cut append and closes the life, and every state of the invocation it
  begins reads those rows first.
- A cut `ended` row of an emitted life leaves the life incomplete (`Reachable.cut_ended_reruns`):
  no state of the invocation the resume begins holds an `ended` row of that life, for an
  invocation ends only lives it began; so its resume's skip does not skip a task whose key's
  last journal row names the life, and runs it again (`emittedCut`) when nothing else makes it
  run again (`resumeSkip_emittedCut`).
-/

namespace Contraagent

namespace PipelineState

/-- In every state a run reaches, the notices log of each key is one that appends reached from
an empty file, its last line is ended, and every row its readers read is a row an append was
given, every byte of its line on disk. -/
theorem Reachable.noticesRead {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (key : Key) :
    (s.noticesLog key).tail = [] ∧ ∃ given : List NoticeRow,
      Log.Reachable (s.noticesLog key) (given.map cfg.noticeFormat.render)
        ∧ ∀ row ∈ s.noticesOf cfg key, row ∈ given ∧ cfg.noticeFormat.render row ∈ (s.noticesLog key).read := by
  obtain ⟨ended, given, reached⟩ := h.components.noticesLogs key
  exact ⟨ended, given, reached, fun row mem =>
    ⟨Log.Reachable.rows_given cfg.noticeFormat reached row mem, Log.Reachable.rows_whole cfg.noticeFormat reached mem⟩⟩

/-- In every state a run reaches, the emitted rows log of each key is one that appends reached
from an empty file, its last line is ended, and every row its readers read is a row an append
was given, every byte of its line on disk. -/
theorem Reachable.emittedRead {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (key : Key) :
    (s.emittedLog key).tail = [] ∧ ∃ given : List EmittedRow,
      Log.Reachable (s.emittedLog key) (given.map cfg.emittedFormat.render)
        ∧ ∀ row ∈ s.emittedOf cfg key, row ∈ given ∧ cfg.emittedFormat.render row ∈ (s.emittedLog key).read := by
  obtain ⟨ended, given, reached⟩ := h.components.emittedLogs key
  exact ⟨ended, given, reached, fun row mem =>
    ⟨Log.Reachable.rows_given cfg.emittedFormat reached row mem, Log.Reachable.rows_whole cfg.emittedFormat reached mem⟩⟩

/-! ## A cut append, as a resume reads it -/

/-- The cut append of a log among appends to logs of keys that differ is the first of its key. -/
theorem find_cut {Row : Type} {cuts : List (Key × Row × Nat)} (nodup : (cuts.map (·.1)).Nodup) {key : Key} {row : Row}
    {written : Nat} (held : (key, row, written) ∈ cuts) : cuts.find? (·.1 == key) = some (key, row, written) := by
  induction cuts with
  | nil => cases held
  | cons cut rest ih =>
    obtain ⟨notLater, restNodup⟩ := List.nodup_cons.mp nodup
    rw [List.find?_cons]
    rcases List.mem_cons.mp held with first | later
    · subst first
      simp
    · have differ : cut.1 ≠ key := fun same =>
        notLater (List.mem_map.mpr ⟨(key, row, written), later, by show key = cut.1; exact same.symm⟩)
      have differB : (cut.1 == key) = false := by simpa using differ
      simp only [differB]
      exact ih restNodup later

/-- A row of a cut append that fewer bytes than the row reached the disk of is none the resume
reads. -/
theorem cutRow_short {Row : Type} {format : RowFormat Row} {cuts : List (Key × Row × Nat)}
    (nodup : (cuts.map (·.1)).Nodup) {key : Key} {row : Row} {written : Nat} (held : (key, row, written) ∈ cuts)
    (short : written < (format.render row).length) : cutRow format cuts key = [] := by
  unfold cutRow
  rw [find_cut nodup held]
  have long : ¬ (format.render row).length ≤ written := by omega
  simp [long]

/-- Logs held by key that a cut append of the log of `key` left hold an entry of `key`. -/
theorem lookup_cutLogs_cut {Row : Type} (format : RowFormat Row) :
    ∀ (cuts : List (Key × Row × Nat)) (logs : List (Key × Log)) {key : Key},
      (∃ row written, (key, row, written) ∈ cuts) → ((cutLogs format logs cuts).lookup key).isSome = true := by
  intro cuts logs key had
  cases found : (cutLogs format logs cuts).lookup key with
  | some _ => rfl
  | none =>
    obtain ⟨_, uncut⟩ := lookup_cutLogs format cuts logs key found
    obtain ⟨row, written, held⟩ := had
    have := List.find?_eq_none.mp uncut (key, row, written) held
    simp at this

/-- A cut notices row is never read. When fewer bytes of the row the run was appending to the
notices log of `key` than the row reached the disk, as the invocation that reached `ended` ended,
the resume reads the rows the log held before and closes the life; and every state of the
invocation the resume begins reads those rows first, with the rows appended since after them. -/
theorem Reachable.cut_notices_unread {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {ended : PipelineState} (h : Reachable cfg began ids ended) (env : PipelineEnv) (appending : Option TaskResult) {taken : Bool}
    (cut : ended.CutWrites cfg env appending) {key : Key} {row : NoticeRow} {written : Nat}
    (held : (key, row, written) ∈ env.noticesCut) (short : written < (cfg.noticeFormat.render row).length) :
    (ended.resume cfg env appending taken).noticesOf cfg key = Notices.close (ended.noticesOf cfg key)
      ∧ ∀ {ids' : List Task} {t : PipelineState}, Reachable cfg (ended.resume cfg env appending taken) ids' t →
        ∃ added, t.noticesOf cfg key = Notices.close (ended.noticesOf cfg key) ++ added := by
  have none := cutRow_short (format := cfg.noticeFormat) cut.1 held short
  have entry : ((ended.resume cfg env appending taken).notices.lookup key).isSome = true := by
    show (((cutLogs cfg.noticeFormat ended.notices env.noticesCut).map fun entry =>
      (entry.1, entry.2.endLine.changeRows cfg.noticeFormat Notices.close)).lookup key).isSome = true
    rw [lookup_map_snd _ (fun log : Log => log.endLine.changeRows cfg.noticeFormat Notices.close)]
    cases found : (cutLogs cfg.noticeFormat ended.notices env.noticesCut).lookup key with
    | some _ => rfl
    | none =>
      have := lookup_cutLogs_cut cfg.noticeFormat env.noticesCut ended.notices ⟨row, written, held⟩
      rw [found] at this
      cases this
  have resumed := resume_noticesOf_entry cfg env appending ended (h.logsEnded.1 key) cut.1 entry
  rw [none, List.append_nil] at resumed
  refine ⟨resumed, fun next => ?_⟩
  obtain ⟨added, is, _⟩ := next.handed_after_began key
  exact ⟨added, by rw [is, resumed]⟩

/-- No `ended` row of a life that the log held as an invocation began is among the rows the
invocation wrote. -/
theorem endsOf_after {log added : List EmittedRow} {life : Nat}
    (none : ∀ count, EmittedRow.ended life count ∉ added) : Emitted.endsOf life (log ++ added) = Emitted.endsOf life log := by
  rw [Emitted.endsOf_append]
  have empty : Emitted.endsOf life added = [] := by
    rw [List.eq_nil_iff_forall_not_mem]
    intro count mem
    induction added with
    | nil => cases mem
    | cons row rest ih =>
      cases row with
      | ended l c =>
        simp only [Emitted.endsOf] at mem
        by_cases same : l = life
        · subst same
          simp only [↓reduceIte, List.singleton_append, List.mem_cons] at mem
          rcases mem with rfl | later
          · exact none count List.mem_cons_self
          · exact ih (fun c held => none c (List.mem_cons_of_mem _ held)) later
        · simp only [same, ↓reduceIte, List.nil_append] at mem
          exact ih (fun c held => none c (List.mem_cons_of_mem _ held)) mem
      | began l =>
        simp only [Emitted.endsOf] at mem
        exact ih (fun c held => none c (List.mem_cons_of_mem _ held)) mem
      | emitted l seq attempt session =>
        simp only [Emitted.endsOf] at mem
        exact ih (fun c held => none c (List.mem_cons_of_mem _ held)) mem
      | asked l number attempt session =>
        simp only [Emitted.endsOf] at mem
        exact ih (fun c held => none c (List.mem_cons_of_mem _ held)) mem
  rw [empty, List.append_nil]

/-- A cut `ended` row of an emitted life leaves the life incomplete. When the row the run was
appending to the emitted rows log of `key`, as the invocation that reached `ended` ended, is the
`ended` row of the key's current life (`Emitted.finish`), and fewer bytes of it than the row
reached the disk: in every state of the invocation the resume begins, the life has no `ended`
row, so its count is not known, and the resume's skip does not skip a task of the key whose last
journal row names the life (`emittedCut_reruns`). Of a key whose cut attempt of a cancelled task the
resume records, closing its life (`cutCancels`), this theorem says nothing. -/
theorem Reachable.cut_ended_reruns {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {ended : PipelineState} (h : Reachable cfg began ids ended) (env : PipelineEnv) (appending : Option TaskResult) {taken : Bool}
    (cut : ended.CutWrites cfg env appending) {key : Key} {row : EmittedRow} {written : Nat}
    (uncancelled : (ended.resumeCut cfg env appending).any (·.task.key == key) = false)
    (held : (key, row, written) ∈ env.emittedCut)
    (ending : ended.emittedOf cfg key ++ [row] = Emitted.finish (ended.emittedOf cfg key))
    (short : written < (cfg.emittedFormat.render row).length) :
    ∃ life, Emitted.currentLife (ended.emittedOf cfg key) = some life ∧ row.life = life
      ∧ ∀ {ids' : List Task} {t : PipelineState}, Reachable cfg (ended.resume cfg env appending taken) ids' t →
        Emitted.complete life (t.emittedOf cfg key) = false
          ∧ ∀ (asked : PipelineEnv) (decided : ResumeState) (task : Task) (last : JournalRow), task.key = key →
            t.lastRows.find? (·.key == task.key) = some last → last.emittedLife = some life →
            (resumeSkip (t.resumeEnv cfg asked) t.lastRows decided task).2 = false := by
  -- The row is the `ended` row of the current life, which the log does not end.
  rcases Emitted.finish_log (ended.emittedOf cfg key) with same | ⟨life, current, open_, is⟩
  · have := congrArg List.length (ending.trans same)
    simp at this
  · rw [is] at ending
    have rowIs : row = .ended life (Emitted.rowsOf life (ended.emittedOf cfg key)).length :=
      (List.cons.inj (List.append_cancel_left ending)).1
    refine ⟨life, current, by rw [rowIs]; rfl, fun {ids' t} next => ?_⟩
    -- The resume reads the rows the log held: the cut row is no row.
    have resumed : (ended.resume cfg env appending taken).emittedOf cfg key = ended.emittedOf cfg key := by
      rw [resume_emittedOf cfg env appending ended key (h.logsEnded.2 key) cut.2.1]
      have none : (ended.cutsOf cfg env appending taken).any (·.task.key == key) = false := by
        unfold cutsOf
        split
        · rfl
        · exact uncancelled
      simp only [none, Bool.false_eq_true, ↓reduceIte]
      rw [cutRow_short (format := cfg.emittedFormat) cut.2.1 held short, List.append_nil]
    -- The invocation the resume begins ends only lives it began, and the life began before.
    obtain ⟨added, grown, own⟩ := next.ends_own_lives key
    obtain ⟨fingerprint, beganBefore⟩ :
        ∃ fingerprint, EmittedRow.began life fingerprint ∈ (ended.resume cfg env appending taken).emittedOf cfg key := by
      rw [resumed]
      rcases Emitted.lifeAfter_some _ none life current with nothing | mem
      · cases nothing
      · exact mem
    have incomplete : Emitted.complete life (t.emittedOf cfg key) = false := by
      have ends : Emitted.endsOf life (t.emittedOf cfg key) = Emitted.endsOf life (ended.emittedOf cfg key) := by
        rw [grown, endsOf_after fun count mem => own life count mem fingerprint beganBefore, resumed]
      unfold Emitted.complete
      rw [ends]
      exact open_
    refine ⟨incomplete, fun asked decided task last key' found names => ?_⟩
    refine emittedCut_reruns (t.resumeEnv cfg asked) t.lastRows decided task last found life names ?_
    show Emitted.countOf life (t.emittedOf cfg task.key) = none
    rw [key']
    exact Emitted.countOf_cut life _ incomplete

end PipelineState

/-- info: 'Contraagent.PipelineState.Reachable.cut_notices_unread' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.cut_notices_unread

/-- info: 'Contraagent.PipelineState.Reachable.cut_ended_reruns' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.cut_ended_reruns

/-- info: 'Contraagent.PipelineState.Reachable.noticesRead' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.noticesRead

end Contraagent
