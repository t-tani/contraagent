import Contraagent.Remote.Confine

/-!
# What the worker writes back of a launch's copy of its login

A launch on a login of the worker's gets a copy of it, and its coding agent may refresh the copy.
The worker's own login changes only to a login that names the same account and is newer:

* `loginWriteBack_written_iff`: the decision writes back exactly when the copy changed into a
  login, the worker's own is a login, both name an account, the same one, and the copy is newer.
* `settleLogin_written`: a write-back puts the copy's content in place of the worker's login, and
  that content changed from what the worker placed and is a login of the same account, newer.
* `settleLogin_kept`: any other outcome leaves the worker's login as it was.
* `settleLogin_only`: so the worker's login after a launch is either as it was, or a login of the
  account it named, newer than it.
* `settleLogin_unchanged`, `settleLogin_unfit`: a copy as the worker placed it writes nothing, and
  a copy that is not a regular file the worker reads is discarded.
-/

namespace Contraagent

theorem loginWriteBack_written_iff {source : Option Login} {copy : LoginCopy} :
    loginWriteBack source copy = .written ↔
      ∃ s c a, source = some s ∧ copy = .login c ∧ s.account = some a ∧ c.account = some a ∧ s.fresh < c.fresh := by
  constructor
  · intro h
    cases copy with
    | unfit | unchanged | malformed => simp [loginWriteBack] at h
    | login c =>
      cases source with
      | none => simp [loginWriteBack] at h
      | some s =>
        simp only [loginWriteBack] at h
        split at h
        · rename_i a b sa cb
          by_cases ab : a = b
          · subst ab
            by_cases lt : s.fresh < c.fresh
            · exact ⟨s, c, a, rfl, rfl, sa, cb, lt⟩
            · simp [lt] at h
          · simp [ab] at h
        · cases h
  · rintro ⟨s, c, a, rfl, rfl, sa, ca, lt⟩
    simp [loginWriteBack, sa, ca, lt]

theorem LoginCopy.of_login {α : Type} [DecidableEq α] {parse : α → Option Login} {placed : α} {copy : Option α}
    {l : Login} (h : LoginCopy.of parse placed copy = .login l) :
    ∃ c, copy = some c ∧ c ≠ placed ∧ parse c = some l := by
  cases copy with
  | none => simp [LoginCopy.of] at h
  | some c =>
    simp only [LoginCopy.of] at h
    by_cases e : c = placed
    · simp [e] at h
    · simp only [e, ↓reduceIte] at h
      cases pc : parse c with
      | none => simp [pc] at h
      | some l' =>
        simp only [pc, Option.map_some, Option.getD_some, LoginCopy.login.injEq] at h
        exact ⟨c, rfl, e, h ▸ pc⟩

/-- A write-back puts the copy's content in place of the worker's login: content that changed from
what the worker placed and that is a login naming the worker's account, newer than the worker's. -/
theorem settleLogin_written {α : Type} [DecidableEq α] {parse : α → Option Login} {placed : α} {source copy : Option α}
    (h : (settleLogin parse placed source copy).2 = .written) :
    ∃ c l s a, copy = some c ∧ (settleLogin parse placed source copy).1 = some c ∧ c ≠ placed ∧ parse c = some l ∧
      source.bind parse = some s ∧ s.account = some a ∧ l.account = some a ∧ s.fresh < l.fresh := by
  unfold settleLogin at h ⊢
  split at h
  · rename_i w
    obtain ⟨s, l, a, sp, cl, sa, la, lt⟩ := loginWriteBack_written_iff.mp w
    obtain ⟨c, rfl, ne, pc⟩ := LoginCopy.of_login cl
    exact ⟨c, l, s, a, rfl, rfl, ne, pc, sp, sa, la, lt⟩
  · rename_i o _ no
    exact absurd h no

/-- Any outcome but a write-back leaves the worker's login as it was. -/
theorem settleLogin_kept {α : Type} [DecidableEq α] {parse : α → Option Login} {placed : α} {source copy : Option α}
    (h : (settleLogin parse placed source copy).2 ≠ .written) :
    (settleLogin parse placed source copy).1 = source := by
  unfold settleLogin at h ⊢
  split
  · rename_i w
    simp [w] at h
  · rfl

/-- The worker's login after a launch is as it was, or a login of the account it named, newer than
it: never anything else. -/
theorem settleLogin_only {α : Type} [DecidableEq α] (parse : α → Option Login) (placed : α) (source copy : Option α) :
    (settleLogin parse placed source copy).1 = source ∨
      ∃ c l s a, (settleLogin parse placed source copy).1 = some c ∧ copy = some c ∧ parse c = some l ∧
        source.bind parse = some s ∧ s.account = some a ∧ l.account = some a ∧ s.fresh < l.fresh := by
  by_cases w : (settleLogin parse placed source copy).2 = .written
  · obtain ⟨c, l, s, a, cc, after, _, pc, sp, sa, la, lt⟩ := settleLogin_written w
    exact .inr ⟨c, l, s, a, after, cc, pc, sp, sa, la, lt⟩
  · exact .inl (settleLogin_kept w)

/-- A copy as the worker placed it writes nothing back. -/
theorem settleLogin_unchanged {α : Type} [DecidableEq α] (parse : α → Option Login) (placed : α) (source : Option α) :
    settleLogin parse placed source (some placed) = (source, .unchanged) := by
  simp [settleLogin, LoginCopy.of, loginWriteBack]

/-- A copy that is not a regular file the worker reads is discarded. -/
theorem settleLogin_unfit {α : Type} [DecidableEq α] (parse : α → Option Login) (placed : α) (source : Option α) :
    settleLogin parse placed source none = (source, .unfit) := by
  simp [settleLogin, LoginCopy.of, loginWriteBack]

/-- info: 'Contraagent.settleLogin_only' depends on axioms: [propext, Quot.sound] -/
#guard_msgs in
#print axioms settleLogin_only

end Contraagent
