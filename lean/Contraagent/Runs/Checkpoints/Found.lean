import Contraagent.Runs.Checkpoints

/-!
# A checkpoint's value is the value of every later run

What `Runs/Checkpoints.lean` decides. The log is only appended to (`checkpoint_extends`), so a value
found stays the value found (`find_after`). A call that finds a value of its name and fingerprint
returns it from the record, leaves the log as it was and does not call `fn` (`checkpoint_of_found`).
The value a call returns is the one the log holds after it (`checkpoint_value_found`), so the
promise (`checkpoint_returns_recorded`): after a call of `checkpoint` returned a value, every later
call of the task with the same name and fingerprint, after any calls between, returns that value
unchanged from the record and does not call `fn`. A call whose `fn` raises records nothing of its
own (`checkpoint_raised`), nor one whose row could not be appended (`checkpoint_unwritten`): the next
call with the same name and fingerprint calls `fn` again (`checkpoint_after_nothing`).
-/

namespace Contraagent

namespace Checkpoints

theorem find_append_some {rows : List CheckpointRow} {name fingerprint value : String}
    (found : find rows name fingerprint = some value) (more : List CheckpointRow) :
    find (rows ++ more) name fingerprint = some value := by
  unfold find at found ⊢
  rw [List.find?_append]
  cases first : rows.find? (holds name fingerprint) with
  | none => rw [first] at found; cases found
  | some row => rw [first] at found; exact found

theorem find_append_none {rows : List CheckpointRow} {name fingerprint : String}
    (none_ : find rows name fingerprint = none) (more : List CheckpointRow) :
    find (rows ++ more) name fingerprint = find more name fingerprint := by
  unfold find at none_ ⊢
  rw [List.find?_append]
  simp only [Option.map_eq_none_iff] at none_
  rw [none_]
  rfl

/-- A keep appends to the log, or leaves it as it was. -/
theorem keep_extends (rows : List CheckpointRow) (name fingerprint value : String) (attempt : Nat) (written : Bool) :
    ∃ more, (keep rows name fingerprint value attempt written).1 = rows ++ more := by
  unfold keep
  cases find rows name fingerprint with
  | some first => exact ⟨[], by simp⟩
  | none => cases written <;> simp

/-- The value a keep returns is the one the log holds after it, of its name and fingerprint: the
value kept first. -/
theorem keep_found {rows : List CheckpointRow} {name fingerprint value : String} {attempt : Nat} {written : Bool}
    {got : String} (gave : (keep rows name fingerprint value attempt written).2 = .value got) :
    find (keep rows name fingerprint value attempt written).1 name fingerprint = some got := by
  unfold keep at gave ⊢
  cases found : find rows name fingerprint with
  | some first =>
    rw [found] at gave
    simp only [CheckpointAnswer.value.injEq] at gave
    rw [← gave]
    exact found
  | none =>
    rw [found] at gave
    cases written with
    | false => cases gave
    | true =>
      simp only [ite_true, CheckpointAnswer.value.injEq] at gave ⊢
      rw [find_append_none found, ← gave]
      simp [find, holds]

/-- A call of `checkpoint` appends to the log, or leaves it as it was. -/
theorem checkpoint_extends (rows : List CheckpointRow) (c : CheckpointCall) : ∃ more, (checkpoint rows c).rows = rows ++ more := by
  unfold checkpoint
  cases find rows c.name c.fingerprint with
  | some value => exact ⟨[], by simp⟩
  | none =>
    cases c.called with
    | raised => exact ⟨c.between, rfl⟩
    | value value =>
      obtain ⟨more, grown⟩ := keep_extends (rows ++ c.between) c.name c.fingerprint value c.attempt c.written
      exact ⟨c.between ++ more, by simp only; rw [grown, List.append_assoc]⟩

/-- The calls of later runs append to the log. -/
theorem after_extends (rows : List CheckpointRow) (calls : List CheckpointCall) : ∃ more, after rows calls = rows ++ more := by
  induction calls generalizing rows with
  | nil => exact ⟨[], by simp [after]⟩
  | cons c rest ih =>
    obtain ⟨first, grown⟩ := checkpoint_extends rows c
    obtain ⟨more, later⟩ := ih (checkpoint rows c).rows
    refine ⟨first ++ more, ?_⟩
    show after (checkpoint rows c).rows rest = _
    rw [later, grown, List.append_assoc]

/-- A value found stays the value found, whatever calls come after. -/
theorem find_after {rows : List CheckpointRow} {name fingerprint value : String}
    (found : find rows name fingerprint = some value) (calls : List CheckpointCall) :
    find (after rows calls) name fingerprint = some value := by
  obtain ⟨more, grown⟩ := after_extends rows calls
  rw [grown]
  exact find_append_some found more

/-- A call that finds a value of its name and fingerprint returns it from the record, leaves the log
as it was, and does not call `fn`. -/
theorem checkpoint_of_found {rows : List CheckpointRow} {c : CheckpointCall} {value : String}
    (found : find rows c.name c.fingerprint = some value) :
    checkpoint rows c = { rows := rows, answer := .value value, called := false, fromRecord := true } := by
  unfold checkpoint
  rw [found]

/-- A call that finds no value of its name and fingerprint calls `fn`. -/
theorem checkpoint_called {rows : List CheckpointRow} {c : CheckpointCall}
    (none_ : find rows c.name c.fingerprint = none) : (checkpoint rows c).called = true := by
  unfold checkpoint
  rw [none_]
  cases c.called with
  | raised => rfl
  | value value => rfl

/-- The value a call returns is the one the log holds after it, of the call's name and
fingerprint. -/
theorem checkpoint_value_found {rows : List CheckpointRow} {c : CheckpointCall} {value : String}
    (got : (checkpoint rows c).answer = .value value) :
    find (checkpoint rows c).rows c.name c.fingerprint = some value := by
  cases found : find rows c.name c.fingerprint with
  | some first =>
    rw [checkpoint_of_found found] at got ⊢
    simp only [CheckpointAnswer.value.injEq] at got
    rw [← got]
    exact found
  | none =>
    unfold checkpoint at got ⊢
    rw [found] at got ⊢
    cases called : c.called with
    | raised => rw [called] at got; cases got
    | value fromFn =>
      rw [called] at got
      exact keep_found got

/-- The promise of `checkpoint`: after a call returned a value, every later call of the task with the same
name and fingerprint, in the same attempt, a fresh attempt, a resume or a run that resumes from the
run, whatever calls came between, returns that value unchanged from the record, leaves the log as it
was, and does not call `fn`. -/
theorem checkpoint_returns_recorded {rows : List CheckpointRow} {c : CheckpointCall} {value : String}
    (got : (checkpoint rows c).answer = .value value) (between : List CheckpointCall) {later : CheckpointCall}
    (sameName : later.name = c.name) (sameFingerprint : later.fingerprint = c.fingerprint) :
    checkpoint (after (checkpoint rows c).rows between) later
      = { rows := after (checkpoint rows c).rows between, answer := .value value, called := false, fromRecord := true } := by
  apply checkpoint_of_found
  rw [sameName, sameFingerprint]
  exact find_after (checkpoint_value_found got) between

/-- A call whose `fn` raises records nothing: the log holds only what other threads appended while
`fn` ran, and the task's function gets the error. -/
theorem checkpoint_raised {rows : List CheckpointRow} {c : CheckpointCall}
    (none_ : find rows c.name c.fingerprint = none) (raised : c.called = .raised) :
    checkpoint rows c = { rows := rows ++ c.between, answer := .raised, called := true, fromRecord := false } := by
  unfold checkpoint
  rw [none_, raised]

/-- A call whose row cannot be appended records nothing, and the task's function gets the error,
when no other thread kept the name while `fn` ran. -/
theorem checkpoint_unwritten {rows : List CheckpointRow} {c : CheckpointCall}
    (none_ : find (rows ++ c.between) c.name c.fingerprint = none) (unwritten : c.written = false) :
    checkpoint rows c = { rows := rows ++ c.between, answer := .raised, called := true, fromRecord := false } := by
  have first : find rows c.name c.fingerprint = none := by
    cases found : find rows c.name c.fingerprint with
    | none => rfl
    | some value => rw [find_append_some found] at none_; cases none_
  unfold checkpoint
  rw [first]
  cases c.called with
  | raised => rfl
  | value value => simp [keep, none_, unwritten]

/-- A call that gives the error gave no value from the record. -/
theorem checkpoint_raised_not_from_record {rows : List CheckpointRow} {c : CheckpointCall}
    (raised : (checkpoint rows c).answer = .raised) : (checkpoint rows c).fromRecord = false := by
  unfold checkpoint at raised ⊢
  cases found : find rows c.name c.fingerprint with
  | some value => simp [found] at raised
  | none =>
    cases called : c.called with
    | raised => rfl
    | value value =>
      cases between : find (rows ++ c.between) c.name c.fingerprint with
      | none => simp
      | some first => simp [found, called, keep, between] at raised

/-- After a call that recorded nothing, as no other thread recorded the name either, the next call with the
same name and fingerprint calls `fn` again. -/
theorem checkpoint_after_nothing {rows : List CheckpointRow} {c next : CheckpointCall}
    (none_ : find rows c.name c.fingerprint = none) (nothing : (checkpoint rows c).answer = .raised)
    (apart : find c.between c.name c.fingerprint = none)
    (sameName : next.name = c.name) (sameFingerprint : next.fingerprint = c.fingerprint) :
    (checkpoint (checkpoint rows c).rows next).called = true := by
  have whole : find (rows ++ c.between) c.name c.fingerprint = none := by rw [find_append_none none_, apart]
  have left : (checkpoint rows c).rows = rows ++ c.between := by
    unfold checkpoint at nothing ⊢
    rw [none_] at nothing ⊢
    cases called : c.called with
    | raised => rfl
    | value value =>
      rw [called] at nothing
      simp only [keep, whole] at nothing ⊢
      cases written : c.written with
      | false => simp
      | true => rw [written] at nothing; simp at nothing
  apply checkpoint_called
  rw [left, sameName, sameFingerprint, whole]

end Checkpoints

/-- info: 'Contraagent.Checkpoints.checkpoint_returns_recorded' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Checkpoints.checkpoint_returns_recorded

/-- info: 'Contraagent.Checkpoints.checkpoint_after_nothing' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Checkpoints.checkpoint_after_nothing

end Contraagent
