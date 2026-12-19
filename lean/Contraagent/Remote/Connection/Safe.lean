import Contraagent.Remote.Connection

/-!
# A connection ends each launch in time, and keeps launches apart

Of the description of `Connection`, whatever frames the worker sends and whenever:

* `ConnectionPlay.Reachable.ids_distinct`: each launch number is sent once.
* `ConnectionPlay.Reachable.keys_apart`, `ConnectionPlay.Reachable.workspaces_apart`: no two
  launches of one task, and no two launches in one working directory, are unreleased at
  once. A launch is released only by the worker's `ended`: while the worker has not said that
  a launch's group ended, the connection sends no other launch of its task or in its working
  directory.
* `ConnectionState.Keeps.step`, `ConnectionPlay.Follows.keeps`: a launch's end, once given, stays as
  it is, and so do its release, the time the connection waits for that until, and a cut.
* `ConnectionState.receive_ignores`: the worker's `ended` for a launch the connection never sent,
  for one already released, or to a cut connection changes nothing but the log.
* `ConnectionState.tick_ends`: a tick at a launch's deadline or later ends the launch.
* `ConnectionState.tick_settles`: a tick leaves no launch that the connection ended and the
  worker did not release in time, unless it cuts the connection.
* `ConnectionPlay.Reachable.ended_here_unreported`: a launch the connection ended itself, at its
  deadline, on a cancel or at a cut, is never reported, whatever the worker sends after: the
  runner takes no output and no change of it.
* `ConnectionPlay.Reachable.settles`: a launch whose deadline a tick passed is released, or its
  connection cut, by the first tick `killGrace` later, whatever happens between the two ticks.

So a launch ends once, by its deadline on the run's own clock, and the worker cannot keep the
connection waiting longer than `killGrace` past that: the connection is then cut.
What a cut does on the worker's host is the worker's, and is not proved here.
-/

namespace Contraagent

/-- One method of the connection, called at `now`. -/
inductive ConnectionStep (c : ConnectionConfig) (now : Time) : ConnectionState → ConnectionState → Prop
  | launch (s : ConnectionState) (key : Key) (workspace : String) (timeout : Duration) :
      ConnectionStep c now s (s.launch c now key workspace timeout).2
  | receive (s : ConnectionState) (f : Ended) : ConnectionStep c now s (s.receive f)
  | cancel (s : ConnectionState) (id : LaunchId) : ConnectionStep c now s (s.cancel c now id)
  | cut (s : ConnectionState) (cause : CutCause) : ConnectionStep c now s (s.cut cause)
  | tick (s : ConnectionState) : ConnectionStep c now s (s.tick c now)

/-- A connection with the time of its latest call. -/
structure ConnectionPlay where
  state : ConnectionState := {}
  clock : Time := 0

namespace ConnectionPlay

/-- The plays that follow `p`: any methods, at times that do not go back. -/
inductive Follows (c : ConnectionConfig) (p : ConnectionPlay) : ConnectionPlay → Prop
  | refl : Follows c p p
  | step {q : ConnectionPlay} {now : Time} {s : ConnectionState} :
      Follows c p q → q.clock ≤ now → ConnectionStep c now q.state s → Follows c p { state := s, clock := now }

/-- The plays that follow a new connection. -/
def Reachable (c : ConnectionConfig) (p : ConnectionPlay) : Prop :=
  ∃ clock : Time, Follows c { clock := clock } p

theorem Follows.trans {c : ConnectionConfig} {p q r : ConnectionPlay} (pq : Follows c p q) (qr : Follows c q r) :
    Follows c p r := by
  induction qr with
  | refl => exact pq
  | step _ later step ih => exact .step ih later step

theorem Follows.clock_le {c : ConnectionConfig} {p q : ConnectionPlay} (h : Follows c p q) : p.clock ≤ q.clock := by
  induction h with
  | refl => exact Int.le_refl _
  | step _ later _ ih => exact Int.le_trans ih later

end ConnectionPlay

/-- An unreleased launch of task `key`. -/
def RemoteLaunch.unreleasedOf (key : Key) (l : RemoteLaunch) : Bool :=
  !l.released && l.key == key

/-- An unreleased launch in the working directory `workspace`. -/
def RemoteLaunch.unreleasedIn (workspace : String) (l : RemoteLaunch) : Bool :=
  !l.released && l.workspace == workspace

namespace ConnectionPlay

/-- What every reachable play keeps. Each launch's number is below the next and is no other
launch's; a released launch has ended, and so has every launch of a cut connection; a launch
that ended and that the worker has not released, in a connection not cut, has a time the
connection waits for its release until, at most `killGrace` after the play's clock; and no two
unreleased launches share a task or a working directory. -/
structure Safe (c : ConnectionConfig) (p : ConnectionPlay) : Prop where
  below : ∀ l ∈ p.state.launches, l.id < p.state.next
  nodup : (p.state.launches.map (·.id)).Nodup
  releasedStopped : ∀ l ∈ p.state.launches, l.released = true → l.stop.isSome = true
  closedStopped : p.state.closed = true → ∀ l ∈ p.state.launches, l.stop.isSome = true
  waiting : ∀ l ∈ p.state.launches, l.stop.isSome = true → l.released = false → p.state.closed = false →
    ∃ t, l.cutAt = some t ∧ t ≤ p.clock + c.killGrace
  keysApart : ∀ key, p.state.launches.countP (RemoteLaunch.unreleasedOf key) ≤ 1
  workspacesApart : ∀ workspace, p.state.launches.countP (RemoteLaunch.unreleasedIn workspace) ≤ 1
  reportedReleased : ∀ l ∈ p.state.launches, l.reported = true → l.released = true

theorem Safe.start (c : ConnectionConfig) (clock : Time) : Safe c { clock := clock } where
  below := by simp
  nodup := by simp
  releasedStopped := by simp
  closedStopped := by simp
  waiting := by simp
  keysApart := by simp
  workspacesApart := by simp
  reportedReleased := by simp

theorem Safe.later {c : ConnectionConfig} {s : ConnectionState} {clock now : Time} (h : Safe c ⟨s, clock⟩)
    (later : clock ≤ now) : Safe c ⟨s, now⟩ where
  below := h.below
  nodup := h.nodup
  releasedStopped := h.releasedStopped
  closedStopped := h.closedStopped
  waiting := fun l mem stopped unreleased open_ => by
    obtain ⟨t, at_, le⟩ := h.waiting l mem stopped unreleased open_
    exact ⟨t, at_, Int.le_trans le (Int.add_le_add_right later _)⟩
  keysApart := h.keysApart
  workspacesApart := h.workspacesApart
  reportedReleased := h.reportedReleased

/-- A change of each launch that keeps its number, its task and its working directory, and
never takes a release back. -/
structure Mild (g : RemoteLaunch → RemoteLaunch) : Prop where
  id : ∀ l, (g l).id = l.id
  key : ∀ l, (g l).key = l.key
  workspace : ∀ l, (g l).workspace = l.workspace
  released : ∀ l, l.released = true → (g l).released = true
  reported : ∀ l, (g l).reported = true → l.reported = true ∨ (g l).released = true

theorem Mild.ids {g : RemoteLaunch → RemoteLaunch} (m : Mild g) (ls : List RemoteLaunch) :
    (ls.map g).map (·.id) = ls.map (·.id) := by
  simp [List.map_map, Function.comp_def, m.id]

theorem Mild.keysLe {g : RemoteLaunch → RemoteLaunch} (m : Mild g) (ls : List RemoteLaunch) (key : Key) :
    (ls.map g).countP (RemoteLaunch.unreleasedOf key) ≤ ls.countP (RemoteLaunch.unreleasedOf key) := by
  rw [List.countP_map]
  apply List.countP_mono_left
  intro l _ h
  simp only [Function.comp_apply, RemoteLaunch.unreleasedOf, Bool.and_eq_true, Bool.not_eq_eq_eq_not,
    Bool.not_true, beq_iff_eq] at h ⊢
  refine ⟨?_, by rw [← m.key l]; exact h.2⟩
  cases r : l.released
  · rfl
  · have := m.released l r
    rw [h.1] at this
    exact absurd this (by decide)

theorem Mild.workspacesLe {g : RemoteLaunch → RemoteLaunch} (m : Mild g) (ls : List RemoteLaunch)
    (workspace : String) :
    (ls.map g).countP (RemoteLaunch.unreleasedIn workspace) ≤ ls.countP (RemoteLaunch.unreleasedIn workspace) := by
  rw [List.countP_map]
  apply List.countP_mono_left
  intro l _ h
  simp only [Function.comp_apply, RemoteLaunch.unreleasedIn, Bool.and_eq_true, Bool.not_eq_eq_eq_not,
    Bool.not_true, beq_iff_eq] at h ⊢
  refine ⟨?_, by rw [← m.workspace l]; exact h.2⟩
  cases r : l.released
  · rfl
  · have := m.released l r
    rw [h.1] at this
    exact absurd this (by decide)

/-- A play keeps what every reachable play keeps when a mild change of each launch gives the
new launches and the new launches meet the rest at `now`. -/
theorem Safe.map {c : ConnectionConfig} {s : ConnectionState} {clock now : Time} (h : Safe c ⟨s, clock⟩)
    {g : RemoteLaunch → RemoteLaunch} (m : Mild g) (closed : Bool) (log : List ConnectionEvent)
    (releasedStopped : ∀ l ∈ s.launches, (g l).released = true → (g l).stop.isSome = true)
    (closedStopped : closed = true → ∀ l ∈ s.launches, (g l).stop.isSome = true)
    (waiting : ∀ l ∈ s.launches, (g l).stop.isSome = true → (g l).released = false → closed = false →
      ∃ t, (g l).cutAt = some t ∧ t ≤ now + c.killGrace) :
    Safe c ⟨{ s with launches := s.launches.map g, closed := closed, log := log }, now⟩ where
  below := by
    intro l mem
    obtain ⟨x, xm, rfl⟩ := List.mem_map.mp mem
    rw [m.id]
    exact h.below x xm
  nodup := by
    show ((s.launches.map g).map (·.id)).Nodup
    rw [m.ids]
    exact h.nodup
  releasedStopped := by
    intro l mem
    obtain ⟨x, xm, rfl⟩ := List.mem_map.mp mem
    exact releasedStopped x xm
  closedStopped := by
    intro cl l mem
    obtain ⟨x, xm, rfl⟩ := List.mem_map.mp mem
    exact closedStopped cl x xm
  waiting := by
    intro l mem
    obtain ⟨x, xm, rfl⟩ := List.mem_map.mp mem
    exact waiting x xm
  keysApart := fun key => Nat.le_trans (m.keysLe s.launches key) (h.keysApart key)
  workspacesApart := fun workspace => Nat.le_trans (m.workspacesLe s.launches workspace) (h.workspacesApart workspace)
  reportedReleased := by
    intro l mem r
    obtain ⟨x, xm, rfl⟩ := List.mem_map.mp mem
    rcases m.reported x r with r' | rel
    · exact m.released x (h.reportedReleased x xm r')
    · exact rel

theorem Safe.receive {c : ConnectionConfig} {s : ConnectionState} {clock now : Time} (h : Safe c ⟨s, clock⟩)
    (later : clock ≤ now) (f : Ended) : Safe c ⟨s.receive f, now⟩ := by
  have h' := h.later later
  unfold ConnectionState.receive
  split
  · exact { h' with }
  · rename_i l _
    split
    · exact { h' with }
    · rename_i open_
      simp only [Bool.or_eq_true, not_or, Bool.not_eq_true] at open_
      refine h.map ?_ s.closed _ ?_ ?_ ?_
      · exact {
          id := fun m => by by_cases e : (m.id == f.id && !m.released) = true <;> simp [e, RemoteLaunch.release]
          key := fun m => by by_cases e : (m.id == f.id && !m.released) = true <;> simp [e, RemoteLaunch.release]
          workspace := fun m => by by_cases e : (m.id == f.id && !m.released) = true <;> simp [e, RemoteLaunch.release]
          released := fun m r => by simp [r]
          reported := fun m r => by
            by_cases e : (m.id == f.id && !m.released) = true
            · exact .inr (by simp [e, RemoteLaunch.release])
            · simp only [e, Bool.false_eq_true, ↓reduceIte] at r ⊢
              exact .inl r }
      · intro m mem r
        by_cases e : (m.id == f.id && !m.released) = true
        · simp [e, RemoteLaunch.release]
        · simp only [e, Bool.false_eq_true, ↓reduceIte] at r ⊢
          exact h.releasedStopped m mem r
      · intro cl
        rw [open_.1] at cl
        exact absurd cl (by decide)
      · intro m mem stopped unreleased cl
        by_cases e : (m.id == f.id && !m.released) = true
        · simp [e, RemoteLaunch.release] at unreleased
        · simp only [e, Bool.false_eq_true, ↓reduceIte] at stopped unreleased ⊢
          obtain ⟨t, at_, le⟩ := h.waiting m mem stopped unreleased cl
          exact ⟨t, at_, Int.le_trans le (Int.add_le_add_right later _)⟩

theorem Safe.cancel {c : ConnectionConfig} {s : ConnectionState} {clock now : Time} (h : Safe c ⟨s, clock⟩)
    (later : clock ≤ now) (id : LaunchId) : Safe c ⟨s.cancel c now id, now⟩ := by
  have h' := h.later later
  unfold ConnectionState.cancel
  split
  · split
    · rename_i running
      simp only [Bool.and_eq_true, Bool.not_eq_eq_eq_not, Bool.not_true] at running
      refine h.map ?_ s.closed _ ?_ ?_ ?_
      · exact {
          id := fun m => by
            by_cases e : (m.id == id && m.stop.isNone) = true <;> simp [e, RemoteLaunch.endAt]
          key := fun m => by
            by_cases e : (m.id == id && m.stop.isNone) = true <;> simp [e, RemoteLaunch.endAt]
          workspace := fun m => by
            by_cases e : (m.id == id && m.stop.isNone) = true <;> simp [e, RemoteLaunch.endAt]
          released := fun m r => by
            by_cases e : (m.id == id && m.stop.isNone) = true <;> simp [e, RemoteLaunch.endAt, r]
          reported := fun m r => by
            by_cases e : (m.id == id && m.stop.isNone) = true
            · simp only [e, ↓reduceIte, RemoteLaunch.endAt] at r
              exact .inl r
            · simp only [e, Bool.false_eq_true, ↓reduceIte] at r
              exact .inl r }
      · intro m mem r
        by_cases e : (m.id == id && m.stop.isNone) = true
        · simp [e, RemoteLaunch.endAt]
        · simp only [e, Bool.false_eq_true, ↓reduceIte] at r ⊢
          exact h.releasedStopped m mem r
      · intro cl
        rw [running.1] at cl
        exact absurd cl (by decide)
      · intro m mem stopped unreleased cl
        by_cases e : (m.id == id && m.stop.isNone) = true
        · simp [e, RemoteLaunch.endAt]
        · simp only [e, Bool.false_eq_true, ↓reduceIte] at stopped unreleased ⊢
          obtain ⟨t, at_, le⟩ := h.waiting m mem stopped unreleased cl
          exact ⟨t, at_, Int.le_trans le (Int.add_le_add_right later _)⟩
    · exact h'
  · exact h'

theorem Safe.cut {c : ConnectionConfig} {s : ConnectionState} {clock now : Time} (h : Safe c ⟨s, clock⟩)
    (later : clock ≤ now) (cause : CutCause) : Safe c ⟨s.cut cause, now⟩ := by
  have h' := h.later later
  unfold ConnectionState.cut
  split
  · exact h'
  · refine h.map ?_ true _ ?_ ?_ ?_
    · exact {
        id := fun _ => rfl
        key := fun _ => rfl
        workspace := fun _ => rfl
        released := fun _ r => r
        reported := fun _ r => .inl r }
    · intro m _ _
      cases e : m.stop <;> simp [RemoteLaunch.lose, e]
    · intro _ m _
      cases e : m.stop <;> simp [RemoteLaunch.lose, e]
    · intro _ _ _ _ cl
      exact absurd cl (by decide)

theorem Safe.expire {c : ConnectionConfig} {s : ConnectionState} {clock now : Time} (h : Safe c ⟨s, clock⟩)
    (later : clock ≤ now) : Safe c ⟨s.expire c now, now⟩ := by
  unfold ConnectionState.expire
  refine h.map ?_ s.closed _ ?_ ?_ ?_
  · exact {
      id := fun m => by by_cases e : m.overdue now = true <;> simp [e, RemoteLaunch.endAt]
      key := fun m => by by_cases e : m.overdue now = true <;> simp [e, RemoteLaunch.endAt]
      workspace := fun m => by by_cases e : m.overdue now = true <;> simp [e, RemoteLaunch.endAt]
      released := fun m r => by by_cases e : m.overdue now = true <;> simp [e, RemoteLaunch.endAt, r]
      reported := fun m r => by
        by_cases e : m.overdue now = true
        · simp only [e, ↓reduceIte, RemoteLaunch.endAt] at r
          exact .inl r
        · simp only [e, Bool.false_eq_true, ↓reduceIte] at r
          exact .inl r }
  · intro m mem r
    by_cases e : m.overdue now = true
    · simp [e, RemoteLaunch.endAt]
    · simp only [e, Bool.false_eq_true, ↓reduceIte] at r ⊢
      exact h.releasedStopped m mem r
  · intro cl m mem
    by_cases e : m.overdue now = true
    · simp [e, RemoteLaunch.endAt]
    · simp only [e, Bool.false_eq_true, ↓reduceIte]
      exact h.closedStopped cl m mem
  · intro m mem stopped unreleased cl
    by_cases e : m.overdue now = true
    · simp [e, RemoteLaunch.endAt]
    · simp only [e, Bool.false_eq_true, ↓reduceIte] at stopped unreleased ⊢
      obtain ⟨t, at_, le⟩ := h.waiting m mem stopped unreleased cl
      exact ⟨t, at_, Int.le_trans le (Int.add_le_add_right later _)⟩

theorem Safe.tick {c : ConnectionConfig} {s : ConnectionState} {clock now : Time} (h : Safe c ⟨s, clock⟩)
    (later : clock ≤ now) : Safe c ⟨s.tick c now, now⟩ := by
  unfold ConnectionState.tick
  split
  · exact h.later later
  · have e := h.expire later
    cases found : (s.expire c now).launches.find? (RemoteLaunch.unreleasedAt now) with
    | some l => simp only [found]; exact e.cut (Int.le_refl _) _
    | none => simp only [found]; exact e

theorem Safe.launch {c : ConnectionConfig} {s : ConnectionState} {clock now : Time} (h : Safe c ⟨s, clock⟩)
    (later : clock ≤ now) (key : Key) (workspace : String) (timeout : Duration) :
    Safe c ⟨(s.launch c now key workspace timeout).2, now⟩ := by
  have h' := h.later later
  unfold ConnectionState.launch
  split
  · exact h'
  · rename_i open_
    simp only [Bool.not_eq_true] at open_
    cases found : s.launches.find? (ConnectionState.blocks key workspace) with
    | some l => exact h'
    | none =>
      have clear := List.find?_eq_none.mp found
      refine { below := ?_, nodup := ?_, releasedStopped := ?_, closedStopped := ?_, waiting := ?_,
               keysApart := ?_, workspacesApart := ?_, reportedReleased := ?_ }
      · intro l mem
        simp only [List.mem_append, List.mem_singleton] at mem
        rcases mem with mem | rfl
        · exact Nat.lt_succ_of_lt (h.below l mem)
        · exact Nat.lt_succ_self _
      · show ((s.launches ++ _).map (·.id)).Nodup
        rw [List.map_append, List.nodup_append]
        refine ⟨h.nodup, by simp, ?_⟩
        intro a am b bm
        simp only [List.map_cons, List.map_nil, List.mem_singleton] at bm
        obtain ⟨x, xm, rfl⟩ := List.mem_map.mp am
        rw [bm]
        exact Nat.ne_of_lt (h.below x xm)
      · intro l mem r
        simp only [List.mem_append, List.mem_singleton] at mem
        rcases mem with mem | rfl
        · exact h.releasedStopped l mem r
        · simp at r
      · intro cl
        exact absurd (open_ ▸ cl) (by decide)
      · intro l mem stopped unreleased cl
        simp only [List.mem_append, List.mem_singleton] at mem
        rcases mem with mem | rfl
        · obtain ⟨t, at_, le⟩ := h.waiting l mem stopped unreleased (open_ ▸ cl)
          exact ⟨t, at_, Int.le_trans le (Int.add_le_add_right later _)⟩
        · simp at stopped
      · intro k
        show (s.launches ++ _).countP _ ≤ 1
        rw [List.countP_append]
        by_cases e : key = k
        · subst e
          have zero : s.launches.countP (RemoteLaunch.unreleasedOf key) = 0 := by
            rw [List.countP_eq_zero]
            intro x xm hx
            apply clear x xm
            simp only [RemoteLaunch.unreleasedOf, Bool.and_eq_true, Bool.not_eq_eq_eq_not, Bool.not_true,
              beq_iff_eq] at hx
            simp [ConnectionState.blocks, hx.1, hx.2]
          rw [zero]
          simp only [List.countP_cons, List.countP_nil]
          split <;> simp
        · have : ([{ id := s.next, key, workspace, deadline := now + timeout + c.timeoutGrace }] : List RemoteLaunch).countP
              (RemoteLaunch.unreleasedOf k) = 0 := by
            simp [RemoteLaunch.unreleasedOf, e]
          rw [this]
          simpa using h.keysApart k
      · intro w
        show (s.launches ++ _).countP _ ≤ 1
        rw [List.countP_append]
        by_cases e : workspace = w
        · subst e
          have zero : s.launches.countP (RemoteLaunch.unreleasedIn workspace) = 0 := by
            rw [List.countP_eq_zero]
            intro x xm hx
            apply clear x xm
            simp only [RemoteLaunch.unreleasedIn, Bool.and_eq_true, Bool.not_eq_eq_eq_not, Bool.not_true,
              beq_iff_eq] at hx
            simp [ConnectionState.blocks, hx.1, hx.2]
          rw [zero]
          simp only [List.countP_cons, List.countP_nil]
          split <;> simp
        · have : ([{ id := s.next, key, workspace, deadline := now + timeout + c.timeoutGrace }] : List RemoteLaunch).countP
              (RemoteLaunch.unreleasedIn w) = 0 := by
            simp [RemoteLaunch.unreleasedIn, e]
          rw [this]
          simpa using h.workspacesApart w
      · intro l mem r
        simp only [List.mem_append, List.mem_singleton] at mem
        rcases mem with mem | rfl
        · exact h.reportedReleased l mem r
        · simp at r

theorem Safe.step {c : ConnectionConfig} {s s' : ConnectionState} {clock now : Time} (h : Safe c ⟨s, clock⟩)
    (later : clock ≤ now) (step : ConnectionStep c now s s') : Safe c ⟨s', now⟩ := by
  cases step with
  | launch key workspace timeout => exact h.launch later key workspace timeout
  | receive f => exact h.receive later f
  | cancel id => exact h.cancel later id
  | cut cause => exact h.cut later cause
  | tick => exact h.tick later

theorem Follows.safe {c : ConnectionConfig} {p q : ConnectionPlay} (h : Safe c p) (f : Follows c p q) : Safe c q := by
  induction f with
  | refl => exact h
  | step _ later step ih => exact ih.step later step

theorem Reachable.safe {c : ConnectionConfig} {p : ConnectionPlay} (r : Reachable c p) : Safe c p := by
  obtain ⟨clock, f⟩ := r
  exact Follows.safe (Safe.start c clock) f

/-! ## Each launch number is sent once, and launches are kept apart -/

theorem Reachable.ids_distinct {c : ConnectionConfig} {p : ConnectionPlay} (r : Reachable c p) :
    (p.state.launches.map (·.id)).Nodup :=
  r.safe.nodup

theorem Reachable.keys_apart {c : ConnectionConfig} {p : ConnectionPlay} (r : Reachable c p) (key : Key) :
    p.state.launches.countP (RemoteLaunch.unreleasedOf key) ≤ 1 :=
  r.safe.keysApart key

theorem Reachable.workspaces_apart {c : ConnectionConfig} {p : ConnectionPlay} (r : Reachable c p) (workspace : String) :
    p.state.launches.countP (RemoteLaunch.unreleasedIn workspace) ≤ 1 :=
  r.safe.workspacesApart workspace

end ConnectionPlay

/-! ## A tick ends what is past its deadline, and cuts what the worker keeps -/

namespace ConnectionState

theorem mem_expire {c : ConnectionConfig} {now : Time} {s : ConnectionState} {l : RemoteLaunch}
    (mem : l ∈ (s.expire c now).launches) :
    ∃ m ∈ s.launches, l = if m.overdue now then m.endAt c now Stop.timeout else m := by
  unfold expire at mem
  obtain ⟨m, mm, rfl⟩ := List.mem_map.mp mem
  exact ⟨m, mm, rfl⟩

theorem expire_closed (c : ConnectionConfig) (now : Time) (s : ConnectionState) : (s.expire c now).closed = s.closed := rfl

theorem cut_closed_of_open (cause : CutCause) (s : ConnectionState) (open_ : s.closed = false) :
    (s.cut cause).closed = true := by
  simp [cut, open_]

/-- A tick at `now` leaves no launch whose deadline is `now` or before without its end. -/
theorem tick_ends {c : ConnectionConfig} {now clock : Time} {s : ConnectionState} (h : ConnectionPlay.Safe c ⟨s, clock⟩) :
    ∀ l ∈ (s.tick c now).launches, l.deadline ≤ now → l.stop.isSome = true := by
  intro l mem due
  unfold tick at mem
  split at mem
  · rename_i closed
    exact h.closedStopped closed l mem
  · cases found : (s.expire c now).launches.find? (RemoteLaunch.unreleasedAt now) with
    | some x =>
      rename_i open_
      simp only [found] at mem
      unfold cut at mem
      simp only [expire_closed, open_, Bool.false_eq_true, ↓reduceIte] at mem
      obtain ⟨m, _, rfl⟩ := List.mem_map.mp mem
      cases e : m.stop <;> simp [RemoteLaunch.lose, e]
    | none =>
      simp only [found] at mem
      obtain ⟨m, _, rfl⟩ := mem_expire mem
      by_cases o : m.overdue now = true
      · simp [o, RemoteLaunch.endAt]
      · simp only [o, Bool.false_eq_true, ↓reduceIte] at due ⊢
        simp only [RemoteLaunch.overdue, Bool.and_eq_true, decide_eq_true_eq, not_and] at o
        cases e : m.stop
        · exact absurd due (o (by simp [e]))
        · rfl

/-- A tick at `now` leaves no launch the connection ended and the worker did not release in
time: what waits for its release until `now` or before is released, or the connection is cut. -/
theorem tick_settles (c : ConnectionConfig) (now : Time) (s : ConnectionState) :
    ∀ l ∈ (s.tick c now).launches, (∃ t, l.cutAt = some t ∧ t ≤ now) →
      l.released = true ∨ (s.tick c now).closed = true := by
  intro l mem due
  unfold tick at mem ⊢
  split at mem
  · rename_i closed
    simp [closed]
  · rename_i open_
    simp only [Bool.not_eq_true] at open_
    cases found : (s.expire c now).launches.find? (RemoteLaunch.unreleasedAt now) with
    | some x =>
      right
      simp only [open_, Bool.false_eq_true, ↓reduceIte, found]
      exact cut_closed_of_open _ _ (by rw [expire_closed]; exact open_)
    | none =>
      simp only [found] at mem
      left
      have clear := List.find?_eq_none.mp found l mem
      obtain ⟨t, at_, le⟩ := due
      simp only [RemoteLaunch.unreleasedAt, at_, le] at clear
      cases r : l.released
      · rw [r] at clear
        exact absurd rfl clear
      · rfl

end ConnectionState

/-! ## What a launch was given stays -/

/-- What a later state keeps of a launch: its number, its task and its deadline; its end once
given, with the time the connection waits for its release until and whether the end is the
worker's; and its release. A launch becomes reported only while it has no end. -/
structure RemoteLaunch.Keeps (l l' : RemoteLaunch) : Prop where
  id : l'.id = l.id
  key : l'.key = l.key
  deadline : l'.deadline = l.deadline
  ended : l.stop.isSome = true → l'.stop = l.stop ∧ l'.cutAt = l.cutAt ∧ l'.reported = l.reported
  released : l.released = true → l'.released = true
  reportedFrom : l'.reported = true → l.reported = true ∨ l.stop = none

theorem RemoteLaunch.Keeps.refl (l : RemoteLaunch) : l.Keeps l :=
  ⟨rfl, rfl, rfl, fun _ => ⟨rfl, rfl, rfl⟩, fun r => r, fun r => .inl r⟩

theorem RemoteLaunch.Keeps.trans {l l' l'' : RemoteLaunch} (a : l.Keeps l') (b : l'.Keeps l'') : l.Keeps l'' where
  id := b.id.trans a.id
  key := b.key.trans a.key
  deadline := b.deadline.trans a.deadline
  ended := fun stopped => by
    obtain ⟨s1, c1, r1⟩ := a.ended stopped
    have stopped' : l'.stop.isSome = true := by rw [s1]; exact stopped
    obtain ⟨s2, c2, r2⟩ := b.ended stopped'
    exact ⟨s2.trans s1, c2.trans c1, r2.trans r1⟩
  released := fun r => b.released (a.released r)
  reportedFrom := fun r => by
    rcases b.reportedFrom r with r' | none'
    · exact a.reportedFrom r'
    · right
      cases h : l.stop
      · rfl
      · have := (a.ended (by simp [h])).1
        rw [h, none'] at this
        exact absurd this (by simp)

/-- What a later state keeps: a cut, and each launch, found by its number. -/
structure ConnectionState.Keeps (s s' : ConnectionState) : Prop where
  closed : s.closed = true → s'.closed = true
  launches : ∀ id l, s.find id = some l → ∃ l', s'.find id = some l' ∧ l.Keeps l'

namespace ConnectionState

theorem Keeps.refl (s : ConnectionState) : s.Keeps s :=
  ⟨fun cl => cl, fun _ l found => ⟨l, found, .refl l⟩⟩

theorem Keeps.trans {s s' s'' : ConnectionState} (a : s.Keeps s') (b : s'.Keeps s'') : s.Keeps s'' where
  closed := fun cl => b.closed (a.closed cl)
  launches := fun id l found => by
    obtain ⟨l', f', k'⟩ := a.launches id l found
    obtain ⟨l'', f'', k''⟩ := b.launches id l' f'
    exact ⟨l'', f'', k'.trans k''⟩

theorem Keeps.log {s : ConnectionState} (log : List ConnectionEvent) : s.Keeps { s with log := log } :=
  ⟨fun cl => cl, fun _ l found => ⟨l, found, .refl l⟩⟩

theorem Keeps.map {s : ConnectionState} {g : RemoteLaunch → RemoteLaunch} (each : ∀ l : RemoteLaunch, l.Keeps (g l))
    (closed : Bool) (grows : s.closed = true → closed = true) (log : List ConnectionEvent) :
    s.Keeps { s with launches := s.launches.map g, closed := closed, log := log } where
  closed := grows
  launches := fun id l found => by
    refine ⟨g l, ?_, each l⟩
    unfold find at found ⊢
    show (s.launches.map g).find? (·.id == id) = some (g l)
    rw [List.find?_map]
    have same : ((fun m : RemoteLaunch => m.id == id) ∘ g) = (fun m => m.id == id) := by
      funext m
      simp [(each m).id]
    rw [same, found]
    rfl

theorem keeps_launch (c : ConnectionConfig) (now : Time) (key : Key) (workspace : String) (timeout : Duration)
    (s : ConnectionState) : s.Keeps (s.launch c now key workspace timeout).2 := by
  unfold launch
  split
  · exact .refl s
  · cases s.launches.find? (blocks key workspace) with
    | some l => exact .refl s
    | none =>
      refine ⟨fun cl => cl, fun id l found => ⟨l, ?_, .refl l⟩⟩
      unfold find at found ⊢
      show (s.launches ++ _).find? _ = _
      rw [List.find?_append, found]
      rfl

theorem keeps_receive (f : Ended) (s : ConnectionState) : s.Keeps (s.receive f) := by
  unfold receive
  split
  · exact .log _
  · split
    · exact .log _
    · refine .map (fun m => ?_) s.closed (fun cl => cl) _
      by_cases e : (m.id == f.id && !m.released) = true
      · simp only [e, ↓reduceIte]
        refine ⟨rfl, rfl, rfl, fun stopped => ?_, fun _ => rfl, fun r => ?_⟩
        · cases h : m.stop
          · rw [h] at stopped; exact absurd stopped (by decide)
          · simp [RemoteLaunch.release, h]
        · cases h : m.stop
          · exact .inr rfl
          · left
            simpa [RemoteLaunch.release, h] using r
      · simp only [e, Bool.false_eq_true, ↓reduceIte]
        exact .refl m

theorem keeps_cancel (c : ConnectionConfig) (now : Time) (id : LaunchId) (s : ConnectionState) :
    s.Keeps (s.cancel c now id) := by
  unfold cancel
  split
  · split
    · refine .map (fun m => ?_) s.closed (fun cl => cl) _
      by_cases e : (m.id == id && m.stop.isNone) = true
      · simp only [e, ↓reduceIte]
        simp only [Bool.and_eq_true] at e
        refine ⟨rfl, rfl, rfl, fun stopped => ?_, fun r => r, fun r => .inl r⟩
        rw [Option.isNone_iff_eq_none.mp e.2] at stopped
        exact absurd stopped (by decide)
      · simp only [e, Bool.false_eq_true, ↓reduceIte]
        exact .refl m
    · exact .refl s
  · exact .refl s

theorem keeps_cut (cause : CutCause) (s : ConnectionState) : s.Keeps (s.cut cause) := by
  unfold cut
  split
  · exact .refl s
  · refine Keeps.map (g := RemoteLaunch.lose) (fun m => ⟨rfl, rfl, rfl, fun stopped => ?_, fun r => r, fun r => .inl r⟩) true
      (fun _ => rfl) _
    cases h : m.stop
    · rw [h] at stopped; exact absurd stopped (by decide)
    · simp [RemoteLaunch.lose, h]

theorem keeps_expire (c : ConnectionConfig) (now : Time) (s : ConnectionState) : s.Keeps (s.expire c now) := by
  unfold expire
  refine .map (fun m => ?_) s.closed (fun cl => cl) _
  by_cases e : m.overdue now = true
  · simp only [e, ↓reduceIte]
    simp only [RemoteLaunch.overdue, Bool.and_eq_true] at e
    refine ⟨rfl, rfl, rfl, fun stopped => ?_, fun r => r, fun r => .inl r⟩
    rw [Option.isNone_iff_eq_none.mp e.1] at stopped
    exact absurd stopped (by decide)
  · simp only [e, Bool.false_eq_true, ↓reduceIte]
    exact .refl m

theorem keeps_tick (c : ConnectionConfig) (now : Time) (s : ConnectionState) : s.Keeps (s.tick c now) := by
  unfold tick
  split
  · exact .refl s
  · cases found : (s.expire c now).launches.find? (RemoteLaunch.unreleasedAt now) with
    | some l => simp only [found]; exact (keeps_expire c now s).trans (keeps_cut _ _)
    | none => simp only [found]; exact keeps_expire c now s

theorem Keeps.step {c : ConnectionConfig} {now : Time} {s s' : ConnectionState} (step : ConnectionStep c now s s') :
    s.Keeps s' := by
  cases step with
  | launch key workspace timeout => exact keeps_launch c now key workspace timeout s
  | receive f => exact keeps_receive f s
  | cancel id => exact keeps_cancel c now id s
  | cut cause => exact keeps_cut cause s
  | tick => exact keeps_tick c now s

end ConnectionState

theorem ConnectionPlay.Follows.keeps {c : ConnectionConfig} {p q : ConnectionPlay} (f : Follows c p q) :
    p.state.Keeps q.state := by
  induction f with
  | refl => exact .refl _
  | step _ _ step ih => exact ih.trans (.step step)

/-! ## A frame of a launch that is over changes nothing -/

/-- The worker's `ended` for a launch the connection never sent, for one already released, or to a
cut connection changes nothing but the log: the connection reads it and ignores it. -/
theorem ConnectionState.receive_ignores (f : Ended) (s : ConnectionState)
    (stale : ∀ l, s.find f.id = some l → s.closed = true ∨ l.released = true) :
    (s.receive f).launches = s.launches ∧ (s.receive f).closed = s.closed ∧ (s.receive f).next = s.next := by
  unfold receive
  split
  · exact ⟨rfl, rfl, rfl⟩
  · rename_i l found
    split
    · exact ⟨rfl, rfl, rfl⟩
    · rename_i fresh
      simp only [Bool.or_eq_true, not_or, Bool.not_eq_true] at fresh
      rcases stale l found with cl | rel
      · rw [fresh.1] at cl; exact absurd cl (by decide)
      · rw [fresh.2] at rel; exact absurd rel (by decide)

/-! ## A launch past its deadline settles within the kill grace -/

theorem ConnectionState.mem_of_find {s : ConnectionState} {id : LaunchId} {l : RemoteLaunch} (found : s.find id = some l) :
    l ∈ s.launches :=
  List.mem_of_find?_eq_some found

/-- A launch whose deadline a tick at `t1` passed is settled by a tick at `t2`, `killGrace` after
`t1` or later, whatever the connection is told between the two: it has ended, and the worker
released it or the connection was cut. -/
theorem ConnectionPlay.Reachable.settles {c : ConnectionConfig} {p : ConnectionPlay} (r : Reachable c p) {id : LaunchId}
    {l : RemoteLaunch} (found : p.state.find id = some l) {t1 t2 : Time} (late1 : p.clock ≤ t1)
    (due : l.deadline ≤ t1) {q : ConnectionPlay} (between : Follows c ⟨p.state.tick c t1, t1⟩ q)
    (waited : t1 + c.killGrace ≤ t2) :
    ∃ l', (q.state.tick c t2).find id = some l' ∧ l'.stop.isSome = true ∧
      (l'.released = true ∨ (q.state.tick c t2).closed = true) := by
  have h1 : Safe c ⟨p.state.tick c t1, t1⟩ := r.safe.tick late1
  obtain ⟨l1, f1, k1⟩ := (ConnectionState.keeps_tick c t1 p.state).launches id l found
  have ended1 : l1.stop.isSome = true :=
    ConnectionState.tick_ends r.safe l1 (ConnectionState.mem_of_find f1) (by rw [k1.deadline]; exact due)
  obtain ⟨l2, f2, k2⟩ := between.keeps.launches id l1 f1
  obtain ⟨l3, f3, k3⟩ := (ConnectionState.keeps_tick c t2 q.state).launches id l2 f2
  have k13 := k2.trans k3
  obtain ⟨stop3, cut3, _⟩ := k13.ended ended1
  refine ⟨l3, f3, by rw [stop3]; exact ended1, ?_⟩
  cases rel : l1.released
  · cases cl : (p.state.tick c t1).closed
    · obtain ⟨t, at_, le⟩ := h1.waiting l1 (ConnectionState.mem_of_find f1) ended1 rel cl
      apply ConnectionState.tick_settles c t2 q.state l3 (ConnectionState.mem_of_find f3)
      refine ⟨t, by rw [cut3]; exact at_, ?_⟩
      exact Int.le_trans le waited
    · right
      exact (ConnectionState.keeps_tick c t2 q.state).closed (between.keeps.closed cl)
  · left
    exact k13.released rel

/-- info: 'Contraagent.ConnectionPlay.Reachable.settles' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms ConnectionPlay.Reachable.settles

/-! ## What the connection ended itself is never the worker's -/

/-- A launch with an end that is not reported stays not reported in every later state. -/
theorem ConnectionPlay.Follows.unreported {c : ConnectionConfig} {p q : ConnectionPlay} (between : Follows c p q)
    {id : LaunchId} {l : RemoteLaunch} (found : p.state.find id = some l) (ended : l.stop.isSome = true)
    (unreported : l.reported = false) : ∃ l', q.state.find id = some l' ∧ l'.reported = false := by
  obtain ⟨l', found', keeps⟩ := between.keeps.launches id l found
  exact ⟨l', found', by rw [(keeps.ended ended).2.2]; exact unreported⟩

/-- A launch the connection ended itself, at its deadline, on a cancel or at a cut, has an end
and is not released; such a launch is never reported, in this state or any later one, whatever
the worker sends: the runner takes no output and no change of it. -/
theorem ConnectionPlay.Reachable.ended_here_unreported {c : ConnectionConfig} {p : ConnectionPlay}
    (r : Reachable c p) {id : LaunchId} {l : RemoteLaunch} (found : p.state.find id = some l)
    (ended : l.stop.isSome = true) (unreleased : l.released = false) {q : ConnectionPlay} (between : Follows c p q) :
    ∃ l', q.state.find id = some l' ∧ l'.reported = false := by
  have unreported : l.reported = false := by
    cases h : l.reported
    · rfl
    · have := r.safe.reportedReleased l (ConnectionState.mem_of_find found) h
      rw [unreleased] at this
      exact absurd this (by decide)
  exact between.unreported found ended unreported

/-- info: 'Contraagent.ConnectionPlay.Reachable.ended_here_unreported' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms ConnectionPlay.Reachable.ended_here_unreported

end Contraagent
