import Contraagent.Execution.Run

/-!
# What a skip rests on

Of the description of `resume_skip`: a task is skipped exactly when its key's last row is ok
and not `partial`, the task's `on_resume` is not `runAgain`, no attempt of it was cut by the run's
end, its output reads, the count of the rows it emitted is known, and the row holds the
fingerprint the task is judged by (`resumeSkip_sound`, `resumeSkip_finished`). Whatever notices
or answers the recorded life was handed, of a person or of flow code, the skip is the same: the
row's `notified` is not read (`resumeSkip_ignores_notified`). A task whose kind emits rows or asks
questions and whose row names a life that its emitted rows log holds with no end runs again, for that reason when it would be skipped otherwise;
and the history of a file that tasks fill in is that file's own.
-/

namespace Contraagent

/-- The count of the rows a row's attempt emitted is known when the task's kind emits no rows and
asks no questions, when the row names no life, or when it names one whose count the key's log
gives. -/
theorem emittedKnown_iff (env : ResumeEnv) (key : Key) (row : JournalRow) :
    emittedKnown env key row = true
      ↔ env.emits key = false ∨ row.life = none
        ∨ ∃ life n, row.life = some life ∧ env.emittedCount key life = some n := by
  unfold emittedKnown
  cases env.emits key <;> cases row.life <;> simp [Option.isSome_iff_exists]

/-- A resume skips a task only on its key's last row: ok, not `partial`, with the
fingerprint the task is judged by (`judged`), for a task whose `on_resume` is not `runAgain`,
whose output reads, no attempt of which the run's end cut, and whose row names no life of its
emitted rows or one whose count is known. -/
theorem resumeSkip_sound (env : ResumeEnv) (rows : List JournalRow) (s : ResumeState) (task : Task)
    (skipped : (resumeSkip env rows s task).2 = true) :
    ∃ row as fingerprint,
      rows.find? (·.key == task.key) = some row ∧ judged env rows row task = some (as, fingerprint)
        ∧ row.ok = true ∧ row.stop ≠ Stop.«partial» ∧ row.fingerprint = fingerprint
        ∧ task.onResume ≠ .runAgain ∧ env.reads task = true ∧ env.unfinished task.key = false
        ∧ (env.emits task.key = false ∨ row.life = none
          ∨ ∃ life n, row.life = some life ∧ env.emittedCount task.key life = some n) := by
  unfold resumeSkip at skipped
  split at skipped
  · simp at skipped
  · rename_i row found
    cases same : judged env rows row task with
    | none =>
      simp [same] at skipped
      split at skipped <;> simp at skipped
    | some pair =>
      obtain ⟨as, fingerprint⟩ := pair
      refine ⟨row, as, fingerprint, found, same, ?_⟩
      simp only [same] at skipped
      by_cases finished : finishedBefore row task fingerprint = true
      · by_cases cut : env.unfinished task.key = true
        · simp [finished, cut] at skipped
          split at skipped <;> simp at skipped
        · by_cases reads : env.reads task = true
          · by_cases known : emittedKnown env task.key row = true
            · simp [finishedBefore] at finished
              exact ⟨finished.1.2, by simpa using finished.1.1.2, finished.2, finished.1.1.1, reads,
                by simpa using cut, (emittedKnown_iff env task.key row).mp known⟩
            · simp [finished, cut, reads, known] at skipped
              split at skipped <;> simp at skipped
          · simp [finished, cut, reads] at skipped
            split at skipped <;> simp at skipped
      · simp [finished] at skipped
        split at skipped <;> simp at skipped

/-- A resume that skips a task skips it as well when the counts it reads keep each count it
read of the task's key: a life whose count was known keeps that count. The emitted rows log
of a key only grows, so a skip stays a skip as the log grows. -/
theorem resumeSkip_counted (env : ResumeEnv) (rows : List JournalRow) (s : ResumeState) (task : Task)
    (more : Key → Nat → Option Nat)
    (keeps : ∀ life n, env.emittedCount task.key life = some n → more task.key life = some n)
    (skipped : (resumeSkip env rows s task).2 = true) :
    (resumeSkip { env with emittedCount := more } rows s task).2 = true := by
  obtain ⟨row, as, fingerprint, found, same, ok, whole, recorded, rerun, reads, uncut, known⟩ :=
    resumeSkip_sound env rows s task skipped
  have same' : judged { env with emittedCount := more } rows row task = some (as, fingerprint) := same
  have finished : finishedBefore row task fingerprint = true := by
    simp [finishedBefore, rerun, whole, ok, recorded]
  have known' : emittedKnown { env with emittedCount := more } task.key row = true := by
    rcases known with off | none_ | ⟨life, n, names, counted⟩
    · simp [emittedKnown, off]
    · simp [emittedKnown, none_]
    · simp [emittedKnown, names, keeps life n counted]
  simp [resumeSkip, found, same', finished, uncut, reads, known']

/-- A task that fills in no file is judged as it is, by its own fingerprint. -/
theorem judged_plain (env : ResumeEnv) (rows : List JournalRow) (row : JournalRow) (task : Task)
    (plain : partOf task.fingerprintParts "output_of" = none) :
    judged env rows row task = some (task, task.fingerprint) := by
  simp [judged, plain]

/-- A skipped task that fills in no file has the fingerprint of its key's last row. -/
theorem resumeSkip_same_fingerprint (env : ResumeEnv) (rows : List JournalRow) (s : ResumeState)
    (task : Task) (plain : partOf task.fingerprintParts "output_of" = none)
    (skipped : (resumeSkip env rows s task).2 = true) :
    ∃ row, rows.find? (·.key == task.key) = some row ∧ row.fingerprint = task.fingerprint := by
  obtain ⟨row, as, fingerprint, found, same, _, _, eq, _⟩ := resumeSkip_sound env rows s task skipped
  rw [judged_plain env rows row task plain] at same
  cases same
  exact ⟨row, found, eq⟩

/-- A finished attempt's result is final: a resume skips a task whose key's last row is ok, not
`partial` and holds the fingerprint the task is judged by, of a task that does not rerun on
resume, whose output reads, no attempt of which the run's end cut, and whose row names no life
of its emitted rows or one whose count is known. It asks nothing of the notices or answers the
recorded life was handed. -/
theorem resumeSkip_finished (env : ResumeEnv) (rows : List JournalRow) (s : ResumeState) (task : Task)
    (row : JournalRow) (as : Task) (fingerprint : String) (found : rows.find? (·.key == task.key) = some row)
    (same : judged env rows row task = some (as, fingerprint)) (finished : finishedBefore row task fingerprint = true)
    (whole : env.unfinished task.key = false) (reads : env.reads task = true)
    (known : env.emits task.key = false ∨ row.life = none
      ∨ ∃ life n, row.life = some life ∧ env.emittedCount task.key life = some n) :
    resumeSkip env rows s task = ({ s with skipped := task.key :: s.skipped }, true) := by
  have counted : emittedKnown env task.key row = true := (emittedKnown_iff env task.key row).mpr known
  simp [resumeSkip, found, same, finished, whole, reads, counted]

/-- The digests a file may hold as tasks left it do not read what the rows say of notices. -/
theorem leftDigests_notified (rows : List JournalRow) (told : JournalRow → Bool) (file : String) :
    ∀ (rounds : Nat) (reached : List String),
      leftDigests (rows.map fun r => { r with notified := told r }) file rounds reached
        = leftDigests rows file rounds reached := by
  intro rounds
  induction rounds with
  | zero => intro reached; rfl
  | succ rounds ih =>
    intro reached
    simp only [leftDigests, List.filterMap_map]
    exact ih _

/-- A resume does not read the notices a recorded life was handed: whatever each row says of
them (`notified`), it skips the same tasks and gives the same reason for each task it runs
again. -/
theorem resumeSkip_ignores_notified (env : ResumeEnv) (rows : List JournalRow) (s : ResumeState) (task : Task)
    (told : JournalRow → Bool) :
    resumeSkip env (rows.map fun r => { r with notified := told r }) s task = resumeSkip env rows s task := by
  have found : (rows.map fun r => { r with notified := told r }).find? (·.key == task.key)
      = (rows.find? (·.key == task.key)).map fun r => { r with notified := told r } := by
    rw [List.find?_map]
    rfl
  have left : ∀ (row : JournalRow) (now : String),
      asLeft (rows.map fun r => { r with notified := told r }) { row with notified := told row } now
        = asLeft rows row now := by
    intro row now
    unfold asLeft
    split
    · rfl
    · rw [List.length_map, leftDigests_notified]
  have sameJudged : ∀ row : JournalRow,
      judged env (rows.map fun r => { r with notified := told r }) { row with notified := told row } task
        = judged env rows row task := by
    intro row
    unfold judged
    dsimp only
    cases partOf task.fingerprintParts "output_of" with
    | none => rfl
    | some now =>
      cases partOf row.fingerprintParts "output_of" with
      | none => rfl
      | some recorded => simp only [left]
  unfold resumeSkip
  rw [found]
  cases rows.find? (·.key == task.key) with
  | none => rfl
  | some row =>
    simp only [Option.map_some, sameJudged]
    rfl

/-- A task whose kind emits rows or asks questions, and whose key's last row names a life that has
no `ended` row in its emitted rows log, so that the count of its rows is not known, is never
skipped: it runs again. -/
theorem emittedCut_reruns (env : ResumeEnv) (rows : List JournalRow) (s : ResumeState) (task : Task)
    (row : JournalRow) (found : rows.find? (·.key == task.key) = some row) (emits : env.emits task.key = true)
    (life : Nat) (names : row.life = some life) (unknown : env.emittedCount task.key life = none) :
    (resumeSkip env rows s task).2 = false := by
  cases skips : (resumeSkip env rows s task).2 with
  | false => rfl
  | true =>
    obtain ⟨last, _, _, found', _, _, _, _, _, _, _, known⟩ := resumeSkip_sound env rows s task skips
    rw [found] at found'
    cases found'
    rcases known with off | none_ | ⟨named, n, is, counted⟩
    · rw [emits] at off
      cases off
    · rw [names] at none_
      cases none_
    · rw [names] at is
      cases is
      rw [unknown] at counted
      cases counted

/-- A task that a resume would skip but for the rows it emitted (its row shows it finished,
no attempt of it was cut and its output reads), whose kind emits rows or asks questions and whose
row names a life that has no `ended` row, runs again for that reason. -/
theorem resumeSkip_emittedCut (env : ResumeEnv) (rows : List JournalRow) (s : ResumeState) (task : Task)
    (row : JournalRow) (as : Task) (fingerprint : String) (found : rows.find? (·.key == task.key) = some row)
    (same : judged env rows row task = some (as, fingerprint)) (finished : finishedBefore row task fingerprint = true)
    (whole : env.unfinished task.key = false) (reads : env.reads task = true) (emits : env.emits task.key = true)
    (life : Nat) (names : row.life = some life) (unknown : env.emittedCount task.key life = none) :
    resumeSkip env rows s task
      = ({ s with reruns := (task.key, .emittedCut) :: s.reruns.filter (·.1 != task.key) }, false) := by
  have ok : row.ok = true := by
    simp [finishedBefore] at finished
    exact finished.1.2
  have cut : emittedKnown env task.key row = false := by simp [emittedKnown, emits, names, unknown]
  simp [resumeSkip, found, same, finished, whole, reads, cut, ok]

/-- The history of a file is its own: the rows of tasks that fill in another file add
nothing to the digests it may hold. -/
theorem leftDigests_own_file (rows : List JournalRow) (file : String) :
    ∀ (rounds : Nat) (reached : List String),
      leftDigests rows file rounds reached
        = leftDigests (rows.filter (·.outputOfFile == file)) file rounds reached := by
  intro rounds
  induction rounds with
  | zero => intro reached; rfl
  | succ rounds ih =>
    intro reached
    simp only [leftDigests]
    rw [ih]
    congr 2
    rw [List.filterMap_filter]
    refine congrArg (fun select => (List.filterMap select rows).eraseDups) ?_
    funext r
    by_cases own : (r.outputOfFile == file) = true
    · simp [own]
    · simp [own]
      split <;> rfl

/-- info: 'Contraagent.resumeSkip_sound' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms resumeSkip_sound

/-- info: 'Contraagent.resumeSkip_ignores_notified' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms resumeSkip_ignores_notified

end Contraagent
