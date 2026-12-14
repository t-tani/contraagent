import Contraagent.Execution.Run

/-!
# What a skip rests on

Of the description of `resume_skip`: a task is skipped only when its key's last row is ok
and not `partial`, the task does not rerun on resume, no attempt of it was cut by the run's
end, its output reads, flow code sent it no notice, the count of the rows it emitted is
known, and the row holds the fingerprint the task is judged by; a task that flow code sent
notices runs again, for that reason when it would be skipped otherwise; a task whose row
names a life of its emitted rows that has no end runs again, for that reason when it would
be skipped otherwise; and the history of a file that tasks fill in is that file's own.
-/

namespace Contraagent

/-- The count of the rows a row's attempt emitted is known when the row names no life, or
names one whose count the key's log gives. -/
theorem emittedKnown_iff (env : ResumeEnv) (key : Key) (row : JournalRow) :
    emittedKnown env key row = true
      ↔ row.emittedLife = none ∨ ∃ life n, row.emittedLife = some life ∧ env.emittedCount key life = some n := by
  unfold emittedKnown
  cases row.emittedLife with
  | none => simp
  | some life => simp [Option.isSome_iff_exists]

/-- A resume skips a task only on its key's last row: ok, not `partial`, with the
fingerprint the task is judged by (`judged`), for a task that does not rerun on resume,
whose output reads, no attempt of which the run's end cut, that flow code sent no notice,
and whose row names no life of its emitted rows or one whose count is known. -/
theorem resumeSkip_sound (env : ResumeEnv) (rows : List JournalRow) (s : ResumeState) (task : Task)
    (skipped : (resumeSkip env rows s task).2 = true) :
    ∃ row as fingerprint,
      rows.find? (·.key == task.key) = some row ∧ judged env rows row task = some (as, fingerprint)
        ∧ row.ok = true ∧ row.stop ≠ Stop.«partial» ∧ row.fingerprint = fingerprint
        ∧ task.rerunOnResume = false ∧ env.reads task = true ∧ env.unfinished task.key = false
        ∧ row.notified = false
        ∧ (row.emittedLife = none
          ∨ ∃ life n, row.emittedLife = some life ∧ env.emittedCount task.key life = some n) := by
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
          · by_cases told : row.notified = true
            · simp [finished, cut, reads, told] at skipped
              split at skipped <;> simp at skipped
            · by_cases known : emittedKnown env task.key row = true
              · simp [finishedBefore] at finished
                exact ⟨finished.1.2, by simpa using finished.1.1.2, finished.2, finished.1.1.1, reads,
                  by simpa using cut, by simpa using told, (emittedKnown_iff env task.key row).mp known⟩
              · simp [finished, cut, reads, told, known] at skipped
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
  obtain ⟨row, as, fingerprint, found, same, ok, whole, recorded, rerun, reads, uncut, quiet, known⟩ :=
    resumeSkip_sound env rows s task skipped
  have same' : judged { env with emittedCount := more } rows row task = some (as, fingerprint) := same
  have finished : finishedBefore row task fingerprint = true := by
    simp [finishedBefore, rerun, whole, ok, recorded]
  have known' : emittedKnown { env with emittedCount := more } task.key row = true := by
    rcases known with none_ | ⟨life, n, names, counted⟩
    · simp [emittedKnown, none_]
    · simp [emittedKnown, names, keeps life n counted]
  simp [resumeSkip, found, same', finished, uncut, reads, quiet, known']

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

/-- A task whose key's last row says that flow code sent it notices is never skipped: it
runs again. -/
theorem notified_reruns (env : ResumeEnv) (rows : List JournalRow) (s : ResumeState) (task : Task)
    (row : JournalRow) (found : rows.find? (·.key == task.key) = some row) (notified : row.notified = true) :
    (resumeSkip env rows s task).2 = false := by
  cases skips : (resumeSkip env rows s task).2 with
  | false => rfl
  | true =>
    obtain ⟨last, _, _, found', _, _, _, _, _, _, _, quiet, _⟩ := resumeSkip_sound env rows s task skips
    rw [found] at found'
    cases found'
    rw [notified] at quiet
    cases quiet

/-- A task that a resume would skip but for the notices flow code sent it (its row shows it
finished, no attempt of it was cut, and its output reads) runs again for that reason. -/
theorem resumeSkip_notified (env : ResumeEnv) (rows : List JournalRow) (s : ResumeState) (task : Task)
    (row : JournalRow) (as : Task) (fingerprint : String) (found : rows.find? (·.key == task.key) = some row)
    (same : judged env rows row task = some (as, fingerprint)) (finished : finishedBefore row task fingerprint = true)
    (whole : env.unfinished task.key = false) (reads : env.reads task = true) (notified : row.notified = true) :
    resumeSkip env rows s task
      = ({ s with reruns := (task.key, .notified) :: s.reruns.filter (·.1 != task.key) }, false) := by
  have ok : row.ok = true := by
    simp [finishedBefore] at finished
    exact finished.1.2
  simp [resumeSkip, found, same, finished, whole, reads, notified, ok]

/-- A task whose key's last row names a life of its emitted rows that has no `ended` row,
so that the count of its rows is not known, is never skipped: it runs again. -/
theorem emittedCut_reruns (env : ResumeEnv) (rows : List JournalRow) (s : ResumeState) (task : Task)
    (row : JournalRow) (found : rows.find? (·.key == task.key) = some row) (life : Nat)
    (names : row.emittedLife = some life) (unknown : env.emittedCount task.key life = none) :
    (resumeSkip env rows s task).2 = false := by
  cases skips : (resumeSkip env rows s task).2 with
  | false => rfl
  | true =>
    obtain ⟨last, _, _, found', _, _, _, _, _, _, _, _, known⟩ := resumeSkip_sound env rows s task skips
    rw [found] at found'
    cases found'
    rcases known with none_ | ⟨named, n, is, counted⟩
    · rw [names] at none_
      cases none_
    · rw [names] at is
      cases is
      rw [unknown] at counted
      cases counted

/-- A task that a resume would skip but for the rows it emitted (its row shows it finished,
no attempt of it was cut, its output reads and flow code sent it no notice), whose row names
a life that has no `ended` row, runs again for that reason. -/
theorem resumeSkip_emittedCut (env : ResumeEnv) (rows : List JournalRow) (s : ResumeState) (task : Task)
    (row : JournalRow) (as : Task) (fingerprint : String) (found : rows.find? (·.key == task.key) = some row)
    (same : judged env rows row task = some (as, fingerprint)) (finished : finishedBefore row task fingerprint = true)
    (whole : env.unfinished task.key = false) (reads : env.reads task = true) (quiet : row.notified = false)
    (life : Nat) (names : row.emittedLife = some life) (unknown : env.emittedCount task.key life = none) :
    resumeSkip env rows s task
      = ({ s with reruns := (task.key, .emittedCut) :: s.reruns.filter (·.1 != task.key) }, false) := by
  have ok : row.ok = true := by
    simp [finishedBefore] at finished
    exact finished.1.2
  have cut : emittedKnown env task.key row = false := by simp [emittedKnown, names, unknown]
  simp [resumeSkip, found, same, finished, whole, reads, quiet, cut, ok]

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

end Contraagent
