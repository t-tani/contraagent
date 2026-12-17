import Contraagent.Runs.Remembered

/-!
# A value remembered is the value of every later run

What `Runs/Remembered.lean` decides. The log is only appended to (`remember_extends`), so a value
found stays the value found (`find_after`). A call that finds a value of its name and fingerprint
returns it, leaves the log as it was and does not call `fn` (`remember_of_found`). The value a call
returns is the one the log holds after it (`remember_value_found`), so the promise
(`remember_returns_remembered`): after a call of `remember` returned a value, every later call of
the task with the same name and fingerprint, after any calls between, returns that value unchanged
and does not call `fn`. A call whose `fn` raises keeps nothing of its own (`remember_raised`), nor
one whose row could not be appended (`remember_unwritten`): the next call with the same name and
fingerprint calls `fn` again (`remember_after_nothing`).
-/

namespace Contraagent

namespace Remembered

theorem find_append_some {rows : List RememberedRow} {name fingerprint value : String}
    (found : find rows name fingerprint = some value) (more : List RememberedRow) :
    find (rows ++ more) name fingerprint = some value := by
  unfold find at found ⊢
  rw [List.find?_append]
  cases first : rows.find? (holds name fingerprint) with
  | none => rw [first] at found; cases found
  | some row => rw [first] at found; exact found

theorem find_append_none {rows : List RememberedRow} {name fingerprint : String}
    (none_ : find rows name fingerprint = none) (more : List RememberedRow) :
    find (rows ++ more) name fingerprint = find more name fingerprint := by
  unfold find at none_ ⊢
  rw [List.find?_append]
  simp only [Option.map_eq_none_iff] at none_
  rw [none_]
  rfl

/-- A keep appends to the log, or leaves it as it was. -/
theorem keep_extends (rows : List RememberedRow) (name fingerprint value : String) (attempt : Nat) (written : Bool) :
    ∃ more, (keep rows name fingerprint value attempt written).1 = rows ++ more := by
  unfold keep
  cases find rows name fingerprint with
  | some first => exact ⟨[], by simp⟩
  | none => cases written <;> simp

/-- The value a keep returns is the one the log holds after it, of its name and fingerprint: the
value kept first. -/
theorem keep_found {rows : List RememberedRow} {name fingerprint value : String} {attempt : Nat} {written : Bool}
    {got : String} (gave : (keep rows name fingerprint value attempt written).2 = .value got) :
    find (keep rows name fingerprint value attempt written).1 name fingerprint = some got := by
  unfold keep at gave ⊢
  cases found : find rows name fingerprint with
  | some first =>
    rw [found] at gave
    simp only [RememberAnswer.value.injEq] at gave
    rw [← gave]
    exact found
  | none =>
    rw [found] at gave
    cases written with
    | false => cases gave
    | true =>
      simp only [ite_true, RememberAnswer.value.injEq] at gave ⊢
      rw [find_append_none found, ← gave]
      simp [find, holds]

/-- A call of `remember` appends to the log, or leaves it as it was. -/
theorem remember_extends (rows : List RememberedRow) (c : RememberCall) : ∃ more, (remember rows c).rows = rows ++ more := by
  unfold remember
  cases find rows c.name c.fingerprint with
  | some value => exact ⟨[], by simp⟩
  | none =>
    cases c.called with
    | raised => exact ⟨c.between, rfl⟩
    | value value =>
      obtain ⟨more, grown⟩ := keep_extends (rows ++ c.between) c.name c.fingerprint value c.attempt c.written
      exact ⟨c.between ++ more, by simp only; rw [grown, List.append_assoc]⟩

/-- The calls of later runs append to the log. -/
theorem after_extends (rows : List RememberedRow) (calls : List RememberCall) : ∃ more, after rows calls = rows ++ more := by
  induction calls generalizing rows with
  | nil => exact ⟨[], by simp [after]⟩
  | cons c rest ih =>
    obtain ⟨first, grown⟩ := remember_extends rows c
    obtain ⟨more, later⟩ := ih (remember rows c).rows
    refine ⟨first ++ more, ?_⟩
    show after (remember rows c).rows rest = _
    rw [later, grown, List.append_assoc]

/-- A value found stays the value found, whatever calls come after. -/
theorem find_after {rows : List RememberedRow} {name fingerprint value : String}
    (found : find rows name fingerprint = some value) (calls : List RememberCall) :
    find (after rows calls) name fingerprint = some value := by
  obtain ⟨more, grown⟩ := after_extends rows calls
  rw [grown]
  exact find_append_some found more

/-- A call that finds a value of its name and fingerprint returns it, leaves the log as it
was, and does not call `fn`. -/
theorem remember_of_found {rows : List RememberedRow} {c : RememberCall} {value : String}
    (found : find rows c.name c.fingerprint = some value) :
    remember rows c = { rows := rows, answer := .value value, called := false } := by
  unfold remember
  rw [found]

/-- A call that finds no value of its name and fingerprint calls `fn`. -/
theorem remember_called {rows : List RememberedRow} {c : RememberCall}
    (none_ : find rows c.name c.fingerprint = none) : (remember rows c).called = true := by
  unfold remember
  rw [none_]
  cases c.called with
  | raised => rfl
  | value value => rfl

/-- The value a call returns is the one the log holds after it, of the call's name and
fingerprint. -/
theorem remember_value_found {rows : List RememberedRow} {c : RememberCall} {value : String}
    (got : (remember rows c).answer = .value value) :
    find (remember rows c).rows c.name c.fingerprint = some value := by
  cases found : find rows c.name c.fingerprint with
  | some first =>
    rw [remember_of_found found] at got ⊢
    simp only [RememberAnswer.value.injEq] at got
    rw [← got]
    exact found
  | none =>
    unfold remember at got ⊢
    rw [found] at got ⊢
    cases called : c.called with
    | raised => rw [called] at got; cases got
    | value fromFn =>
      rw [called] at got
      exact keep_found got

/-- The promise of `remember`: after a call returned a value, every later call of the task with the same
name and fingerprint, in the same attempt, a fresh attempt, a resume or a run that resumes from the
run, whatever calls came between, returns that value unchanged, leaves the log as it was, and does
not call `fn`. -/
theorem remember_returns_remembered {rows : List RememberedRow} {c : RememberCall} {value : String}
    (got : (remember rows c).answer = .value value) (between : List RememberCall) {later : RememberCall}
    (sameName : later.name = c.name) (sameFingerprint : later.fingerprint = c.fingerprint) :
    remember (after (remember rows c).rows between) later
      = { rows := after (remember rows c).rows between, answer := .value value, called := false } := by
  apply remember_of_found
  rw [sameName, sameFingerprint]
  exact find_after (remember_value_found got) between

/-- A call whose `fn` raises keeps nothing: the log holds only what other threads appended while
`fn` ran, and the task's function gets the error. -/
theorem remember_raised {rows : List RememberedRow} {c : RememberCall}
    (none_ : find rows c.name c.fingerprint = none) (raised : c.called = .raised) :
    remember rows c = { rows := rows ++ c.between, answer := .raised, called := true } := by
  unfold remember
  rw [none_, raised]

/-- A call whose row cannot be appended keeps nothing, and the task's function gets the error,
when no other thread kept the name while `fn` ran. -/
theorem remember_unwritten {rows : List RememberedRow} {c : RememberCall}
    (none_ : find (rows ++ c.between) c.name c.fingerprint = none) (unwritten : c.written = false) :
    remember rows c = { rows := rows ++ c.between, answer := .raised, called := true } := by
  have first : find rows c.name c.fingerprint = none := by
    cases found : find rows c.name c.fingerprint with
    | none => rfl
    | some value => rw [find_append_some found] at none_; cases none_
  unfold remember
  rw [first]
  cases c.called with
  | raised => rfl
  | value value => simp [keep, none_, unwritten]

/-- After a call that kept nothing, as no other thread kept the name either, the next call with the
same name and fingerprint calls `fn` again. -/
theorem remember_after_nothing {rows : List RememberedRow} {c next : RememberCall}
    (none_ : find rows c.name c.fingerprint = none) (nothing : (remember rows c).answer = .raised)
    (apart : find c.between c.name c.fingerprint = none)
    (sameName : next.name = c.name) (sameFingerprint : next.fingerprint = c.fingerprint) :
    (remember (remember rows c).rows next).called = true := by
  have whole : find (rows ++ c.between) c.name c.fingerprint = none := by rw [find_append_none none_, apart]
  have left : (remember rows c).rows = rows ++ c.between := by
    unfold remember at nothing ⊢
    rw [none_] at nothing ⊢
    cases called : c.called with
    | raised => rfl
    | value value =>
      rw [called] at nothing
      simp only [keep, whole] at nothing ⊢
      cases written : c.written with
      | false => simp
      | true => rw [written] at nothing; simp at nothing
  apply remember_called
  rw [left, sameName, sameFingerprint, whole]

end Remembered

/-- info: 'Contraagent.Remembered.remember_returns_remembered' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Remembered.remember_returns_remembered

/-- info: 'Contraagent.Remembered.remember_after_nothing' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Remembered.remember_after_nothing

end Contraagent
