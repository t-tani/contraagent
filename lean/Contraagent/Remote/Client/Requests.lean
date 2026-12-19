import Contraagent.Remote.Client
import Contraagent.Remote.Connection.Safe
import Contraagent.Runs.Emitted.Numbered

/-!
# A request of a launch on a worker is recorded as its own, before its reply

Of the description of `_Wire`'s requests, whatever frames the worker sends and whenever:

* `Wire.request_local`: a request that the connection takes is answered with the function a
  launch on the run's host goes through, on its task's logs: the logs change as they would for
  that launch, and the reply is what that function answers.
* `Wire.request_own`: such a request changes the logs of the launch's task alone, and every row
  it appends names the session and the attempt the launch is a round of;
  `Wire.Follows.callerOf_launch` and `Wire.Follows.requestOf_launch`: that task and that session
  are the ones the run sent the launch with, in every later state. The worker names the launch;
  no request names a task or a session.
* `Wire.request_refused`, `Wire.Follows.refused_after_cut`: a request once the connection is
  cut, or of a launch that ended or was never sent, records nothing, and its reply is `refused`.
* `Wire.Reachable.replied_recorded`: every reply the run wrote reports what the logs hold: the
  number of a row only once the row is in the emitted rows log, the number of a question once
  its life holds it, an answer handed and notices handed only once the notices log records the
  handing; in the state the reply was written in and in every later one.
-/

namespace Contraagent

/-! ## The rows a request appends -/

/-- A row of an emitted rows log that names the session and the attempt of `c`. -/
def EmittedRow.By (c : Caller) : EmittedRow → Prop
  | .emitted _ _ attempt session _ => attempt = c.attempt ∧ session = c.session
  | .asked _ _ attempt session => attempt = c.attempt ∧ session = c.session
  | _ => False

/-- A row of a notices log that names the session of `c`. -/
def NoticeRow.By (c : Caller) : NoticeRow → Prop
  | .handed session _ _ => session = c.session
  | .answered session _ => session = c.session
  | _ => False

theorem emit_appends (cap : Option Nat) (attempt : Nat) (session : String) (log : List EmittedRow) :
    ∃ extra, (Emitted.emit cap attempt session log).1 = log ++ extra ∧
      ∀ row ∈ extra, ∃ life seq, row = .emitted life seq attempt session none := by
  unfold Emitted.emit
  split
  · exact ⟨[], by simp, by simp⟩
  · split
    · exact ⟨[], by simp, by simp⟩
    · dsimp only
      split
      · refine ⟨_, rfl, fun row h => ?_⟩
        simp only [List.mem_singleton] at h
        exact ⟨_, _, h⟩
      · exact ⟨[], by simp, by simp⟩

theorem ask_appends (cap : Option Nat) (attempt : Nat) (session : String) (same : Nat → Bool) (log : List EmittedRow) :
    ∃ extra, (Emitted.ask cap attempt session same log).1 = log ++ extra ∧
      ∀ row ∈ extra, ∃ life number, row = .asked life number attempt session := by
  unfold Emitted.ask
  split
  · exact ⟨[], by simp, by simp⟩
  · split
    · exact ⟨[], by simp, by simp⟩
    · dsimp only
      split
      · exact ⟨[], by simp, by simp⟩
      · split
        · refine ⟨_, rfl, fun row h => ?_⟩
          simp only [List.mem_singleton] at h
          exact ⟨_, _, h⟩
        · exact ⟨[], by simp, by simp⟩

theorem handAnswer_appends (session : String) (life question : Nat) (log : List NoticeRow) :
    ∃ extra, (Notices.handAnswer session life question log).1 = log ++ extra ∧
      ∀ row ∈ extra, ∃ n, row = .answered session n := by
  unfold Notices.handAnswer
  split
  · exact ⟨[], by simp, by simp⟩
  · split
    · exact ⟨[], by simp, by simp⟩
    · split
      · exact ⟨[], by simp, by simp⟩
      · refine ⟨_, rfl, fun row h => ?_⟩
        simp only [List.mem_singleton] at h
        exact ⟨_, h⟩

theorem take_appends (session : String) (point : NoticePoint) (log : List NoticeRow) :
    ∃ extra, (Notices.take session point log).1 = log ++ extra ∧
      ∀ row ∈ extra, ∃ numbers, row = .handed session point numbers := by
  unfold Notices.take
  split
  · exact ⟨[], by simp, by simp⟩
  · dsimp only
    split
    · exact ⟨[], by simp, by simp⟩
    · refine ⟨_, rfl, fun row h => ?_⟩
      simp only [List.mem_singleton] at h
      exact ⟨_, h⟩

/-- What a request does of its task's logs: it appends rows to them, each naming the session and
the attempt of the caller. -/
theorem Caller.handle_appends (c : Caller) (req : Request) (e : List EmittedRow) (ns : List NoticeRow) :
    ∃ xe xn, (c.handle req e ns).1 = e ++ xe ∧ (c.handle req e ns).2.1 = ns ++ xn ∧
      (∀ row ∈ xe, row.By c) ∧ ∀ row ∈ xn, row.By c := by
  cases req with
  | emit =>
    obtain ⟨xe, he, by_⟩ := emit_appends c.maxEmitted c.attempt c.session e
    refine ⟨xe, [], he, by simp [Caller.handle], fun row h => ?_, by simp⟩
    obtain ⟨_, _, rfl⟩ := by_ row h
    exact ⟨rfl, rfl⟩
  | ask same =>
    obtain ⟨xe, he, by_⟩ := ask_appends c.maxEmitted c.attempt c.session (fun n => same.contains n) e
    have rows : ∀ row ∈ xe, row.By c := fun row h => by
      obtain ⟨_, _, rfl⟩ := by_ row h
      exact ⟨rfl, rfl⟩
    simp only [Caller.handle]
    split
    · rename_i q life _ _
      obtain ⟨xn, hn, by_n⟩ := handAnswer_appends c.session life q ns
      refine ⟨xe, xn, he, hn, rows, fun row h => ?_⟩
      obtain ⟨_, rfl⟩ := by_n row h
      rfl
    · exact ⟨xe, [], he, by simp, rows, by simp⟩
    · exact ⟨xe, [], he, by simp, rows, by simp⟩
  | pending => exact ⟨[], [], by simp [Caller.handle], by simp [Caller.handle], by simp, by simp⟩
  | take point =>
    obtain ⟨xn, hn, by_⟩ := take_appends c.session point ns
    refine ⟨[], xn, by simp [Caller.handle], hn, by simp, fun row h => ?_⟩
    obtain ⟨_, rfl⟩ := by_ row h
    rfl

/-! ## What a reply reports is recorded -/

/-- What the logs hold once the run replied `r` to a request of the session `c`: the row whose
number it reports, the question whose number it reports in a life, the handing of the answer it
reports, and the handing of the notices it reports. -/
def Reply.Recorded (c : Caller) (e : List EmittedRow) (ns : List NoticeRow) : Reply → Prop
  | .emitted (.ok seq) => ∃ life, EmittedRow.emitted life seq c.attempt c.session none ∈ e
  | .asked (.ok q) a => (∃ life, q < (Emitted.asksOf life e).length) ∧ ∀ x, a = some x → NoticeRow.answered c.session x ∈ ns
  | .taken handed => handed ≠ [] → ∃ point, NoticeRow.handed c.session point handed ∈ ns
  | _ => True

theorem Reply.Recorded.grow {c : Caller} {e : List EmittedRow} {ns : List NoticeRow} {r : Reply}
    (h : r.Recorded c e ns) (xe : List EmittedRow) (xn : List NoticeRow) : r.Recorded c (e ++ xe) (ns ++ xn) := by
  unfold Reply.Recorded at h ⊢
  split at h
  · obtain ⟨life, m⟩ := h
    exact ⟨life, List.mem_append_left _ m⟩
  · obtain ⟨⟨life, lt⟩, a⟩ := h
    refine ⟨⟨life, ?_⟩, fun x hx => List.mem_append_left _ (a x hx)⟩
    simp only [Emitted.asksOf_append, List.length_append]
    omega
  · intro ne
    obtain ⟨point, m⟩ := h ne
    exact ⟨point, List.mem_append_left _ m⟩
  · trivial

theorem answered_of_handed (session : String) (n : Nat) (log : List NoticeRow)
    (handed : (Notices.answersHandedTo session log).contains n = true) : NoticeRow.answered session n ∈ log := by
  induction log with
  | nil => simp [Notices.answersHandedTo] at handed
  | cons row rest ih =>
    cases row with
    | answered s m =>
      simp only [Notices.answersHandedTo, List.contains_append, Bool.or_eq_true] at handed
      rcases handed with here | there
      · by_cases e : (s == session) = true
        · simp only [e, ↓reduceIte, List.contains_cons, List.contains_nil, Bool.or_false, beq_iff_eq] at here
          simp only [beq_iff_eq] at e
          subst e; subst here
          exact List.mem_cons_self
        · simp [e] at here
      · exact List.mem_cons_of_mem _ (ih there)
    | _ =>
      simp only [Notices.answersHandedTo] at handed
      exact List.mem_cons_of_mem _ (ih handed)

theorem emit_recorded (cap : Option Nat) (attempt : Nat) (session : String) (log : List EmittedRow) {seq : Nat}
    (ok : (Emitted.emit cap attempt session log).2 = .ok seq) :
    ∃ life, EmittedRow.emitted life seq attempt session none ∈ (Emitted.emit cap attempt session log).1 := by
  revert ok
  unfold Emitted.emit
  split
  · simp
  · split
    · simp
    · dsimp only
      split
      · intro ok
        simp only [Except.ok.injEq] at ok
        subst ok
        exact ⟨_, List.mem_append_right _ List.mem_cons_self⟩
      · simp

theorem ask_recorded (cap : Option Nat) (attempt : Nat) (session : String) (same : Nat → Bool) (log : List EmittedRow)
    {q : Nat} (ok : (Emitted.ask cap attempt session same log).2 = .ok q) :
    ∃ life, q < (Emitted.asksOf life (Emitted.ask cap attempt session same log).1).length := by
  revert ok
  unfold Emitted.ask
  split
  · simp
  · rename_i life _
    split
    · simp
    · dsimp only
      split
      · rename_i number found
        intro ok
        simp only [Except.ok.injEq] at ok
        subst ok
        exact ⟨life, List.mem_range.mp (List.mem_of_find?_eq_some found)⟩
      · split
        · intro ok
          simp only [Except.ok.injEq] at ok
          subst ok
          refine ⟨life, ?_⟩
          simp [Emitted.asksOf_append, Emitted.asksOf]
        · simp

theorem handAnswer_recorded (session : String) (life question : Nat) (log : List NoticeRow) {x : Nat}
    (handed : (Notices.handAnswer session life question log).2 = some x) :
    NoticeRow.answered session x ∈ (Notices.handAnswer session life question log).1 := by
  revert handed
  unfold Notices.handAnswer
  split
  · simp
  · split
    · simp
    · rename_i n _
      split
      · rename_i already
        intro h
        simp only [Option.some.injEq] at h
        subst h
        exact answered_of_handed session n log already
      · intro h
        simp only [Option.some.injEq] at h
        subst h
        exact List.mem_append_right _ List.mem_cons_self

theorem take_recorded (session : String) (point : NoticePoint) (log : List NoticeRow)
    (some_ : (Notices.take session point log).2 ≠ []) :
    NoticeRow.handed session point (Notices.take session point log).2 ∈ (Notices.take session point log).1 := by
  revert some_
  unfold Notices.take
  split
  · simp
  · dsimp only
    split
    · simp
    · intro _
      exact List.mem_append_right _ List.mem_cons_self

/-- What the run replies to a request is recorded in the logs the request leaves. -/
theorem Caller.handle_recorded (c : Caller) (req : Request) (e : List EmittedRow) (ns : List NoticeRow) :
    (c.handle req e ns).2.2.Recorded c (c.handle req e ns).1 (c.handle req e ns).2.1 := by
  cases req with
  | emit =>
    simp only [Caller.handle]
    cases h : (Emitted.emit c.maxEmitted c.attempt c.session e).2 with
    | error _ => simp [Reply.Recorded]
    | ok seq => simpa [Reply.Recorded] using emit_recorded c.maxEmitted c.attempt c.session e h
  | ask same =>
    simp only [Caller.handle]
    split
    · rename_i q life r _
      refine ⟨ask_recorded c.maxEmitted c.attempt c.session (fun n => same.contains n) e r, fun x hx => ?_⟩
      exact handAnswer_recorded c.session life q ns hx
    · simp [Reply.Recorded]
    · simp [Reply.Recorded]
  | pending => simp [Caller.handle, Reply.Recorded]
  | take point =>
    simp only [Caller.handle, Reply.Recorded]
    intro ne
    exact ⟨point, take_recorded c.session point ns ne⟩

/-! ## A request -/

namespace Wire

@[simp] theorem set_same {α : Type} (f : Key → α) (key : Key) (v : α) : set f key v key = v := by simp [set]

theorem set_other {α : Type} (f : Key → α) {key k : Key} (v : α) (ne : k ≠ key) : set f key v k = f k := by
  simp [set, ne]

/-- A request that the connection takes is answered with the function a launch on the run's
host goes through, on the logs of the launch's task: the logs change as they would for that
launch, and the reply is what that function answers. -/
theorem request_local {w : Wire} {id : LaunchId} {key : Key} {c : Caller} (n : Nat) (req : Request)
    (taken : w.connection.requestOf id = some key) (caller : w.callerOf id = some c) :
    w.request id n req =
      { w with
        emitted := set w.emitted key (c.handle req (w.emitted key) (w.notices key)).1
        notices := set w.notices key (c.handle req (w.emitted key) (w.notices key)).2.1
        replies := ⟨id, n, some (key, c), (c.handle req (w.emitted key) (w.notices key)).2.2⟩ :: w.replies } := by
  simp only [request, taken, caller]

/-- A request that the connection does not take records nothing, and its reply is `refused`. -/
theorem request_refused {w : Wire} {id : LaunchId} (n : Nat) (req : Request) (refused : w.connection.requestOf id = none) :
    w.request id n req = { w with replies := ⟨id, n, none, .refused⟩ :: w.replies } := by
  simp only [request, refused]

/-- A request that the connection takes changes the logs of the launch's task alone, and only
by appending rows, each naming the session and the attempt of the launch. -/
theorem request_own {w : Wire} {id : LaunchId} {key : Key} {c : Caller} (n : Nat) (req : Request)
    (taken : w.connection.requestOf id = some key) (caller : w.callerOf id = some c) :
    (∀ k, k ≠ key → (w.request id n req).emitted k = w.emitted k ∧ (w.request id n req).notices k = w.notices k) ∧
      ∃ xe xn, (w.request id n req).emitted key = w.emitted key ++ xe ∧ (w.request id n req).notices key = w.notices key ++ xn ∧
        (∀ row ∈ xe, row.By c) ∧ ∀ row ∈ xn, row.By c := by
  rw [request_local n req taken caller]
  refine ⟨fun k ne => ⟨set_other _ _ ne, set_other _ _ ne⟩, ?_⟩
  simpa using c.handle_appends req (w.emitted key) (w.notices key)

end Wire

/-- The connection takes a request of launch `id` only while the launch runs on an open
connection, and as a request of the launch's task. -/
theorem ConnectionState.requestOf_some {s : ConnectionState} {id : LaunchId} {key : Key} (taken : s.requestOf id = some key) :
    s.closed = false ∧ ∃ l, s.find id = some l ∧ l.stop = none ∧ l.key = key := by
  unfold requestOf at taken
  split at taken
  · exact absurd taken (by simp)
  · rename_i open_
    refine ⟨by simpa using open_, ?_⟩
    split at taken
    · rename_i l found
      split at taken
      · rename_i running
        simp only [Option.some.injEq] at taken
        exact ⟨l, found, Option.isNone_iff_eq_none.mp running, taken⟩
      · exact absurd taken (by simp)
    · exact absurd taken (by simp)

theorem ConnectionState.requestOf_closed {s : ConnectionState} (id : LaunchId) (closed : s.closed = true) :
    s.requestOf id = none := by
  simp [requestOf, closed]

/-! ## Every reachable state -/

/-- One method of `_Wire` at `now`: a launch it sends with the session it is a round of, a frame
of the worker that the connection decides by, a cancel, a cut, a tick, a request, and the run's
own change of a task's logs. -/
inductive WireStep (c : ConnectionConfig) : Wire → Wire → Prop
  | launch (w : Wire) (now : Time) (key : Key) (workspace : String) (timeout : Duration) (caller : Caller) :
      WireStep c w (w.launch c now key workspace timeout caller).2
  | receive (w : Wire) (f : Ended) : WireStep c w { w with connection := w.connection.receive f }
  | cancel (w : Wire) (now : Time) (id : LaunchId) : WireStep c w { w with connection := w.connection.cancel c now id }
  | cut (w : Wire) (cause : CutCause) : WireStep c w { w with connection := w.connection.cut cause }
  | tick (w : Wire) (now : Time) : WireStep c w { w with connection := w.connection.tick c now }
  | request (w : Wire) (id : LaunchId) (n : Nat) (req : Request) : WireStep c w (w.request id n req)
  | write (w : Wire) (key : Key) (e : List EmittedRow) (ns : List NoticeRow) : WireStep c w (w.write key e ns)

namespace Wire

/-- The states that follow `w`: any methods. -/
inductive Follows (c : ConnectionConfig) (w : Wire) : Wire → Prop
  | refl : Follows c w w
  | step {v v' : Wire} : Follows c w v → WireStep c v v' → Follows c w v'

/-- The states that follow a new connection. -/
def Reachable (c : ConnectionConfig) (w : Wire) : Prop := Follows c {} w

theorem Follows.trans {c : ConnectionConfig} {u v w : Wire} (a : Follows c u v) (b : Follows c v w) : Follows c u w := by
  induction b with
  | refl => exact a
  | step _ s ih => exact .step ih s

/-- The connection of a step is the connection's own step. -/
theorem _root_.Contraagent.WireStep.keeps {c : ConnectionConfig} {w w' : Wire} (step : WireStep c w w') : w.connection.Keeps w'.connection := by
  cases step with
  | launch now key workspace timeout caller =>
    simp only [launch]
    split <;> exact ConnectionState.Keeps.step (.launch (now := now) w.connection key workspace timeout)
  | receive f => exact .step (c := c) (now := 0) (.receive w.connection f)
  | cancel now id => exact .step (.cancel w.connection id)
  | cut cause => exact .step (c := c) (now := 0) (.cut w.connection cause)
  | tick now => exact .step (.tick w.connection)
  | request id n req =>
    simp only [request]
    split <;> exact .refl _
  | write => exact .refl _

theorem Follows.keeps {c : ConnectionConfig} {w w' : Wire} (f : Follows c w w') : w.connection.Keeps w'.connection := by
  induction f with
  | refl => exact .refl _
  | step _ s ih => exact ih.trans s.keeps

/-- Once the connection is cut, every request is refused and records nothing, in every later
state. -/
theorem Follows.refused_after_cut {c : ConnectionConfig} {w w' : Wire} (f : Follows c w w') (cut : w.connection.closed = true)
    (id : LaunchId) (n : Nat) (req : Request) :
    w'.request id n req = { w' with replies := ⟨id, n, none, .refused⟩ :: w'.replies } :=
  request_refused n req (ConnectionState.requestOf_closed id (f.keeps.closed cut))

/-! ### The session of a launch -/

/-- What every reachable state holds of the launches' numbers: each launch the connection sent,
and each session kept, is under a number below the connection's next one. -/
structure Numbered (w : Wire) : Prop where
  callers : ∀ e ∈ w.callers, e.1 < w.connection.next
  launches : ∀ l ∈ w.connection.launches, l.id < w.connection.next

theorem below_map {ls : List RemoteLaunch} {g : RemoteLaunch → RemoteLaunch} (ids : ∀ l, (g l).id = l.id) {n : Nat}
    (h : ∀ l ∈ ls, l.id < n) : ∀ l ∈ ls.map g, l.id < n := by
  intro l mem
  obtain ⟨m, mm, rfl⟩ := List.mem_map.mp mem
  rw [ids]
  exact h m mm

theorem below_launch (c : ConnectionConfig) (now : Time) (key : Key) (workspace : String) (timeout : Duration)
    (s : ConnectionState) (h : ∀ l ∈ s.launches, l.id < s.next) :
    ∀ l ∈ (s.launch c now key workspace timeout).2.launches, l.id < (s.launch c now key workspace timeout).2.next := by
  unfold ConnectionState.launch
  split
  · exact h
  · split
    · exact h
    · intro l mem
      simp only [List.mem_append, List.mem_singleton] at mem
      rcases mem with mem | rfl
      · exact Nat.lt_succ_of_lt (h l mem)
      · simp

theorem below_receive (f : Ended) (s : ConnectionState) (h : ∀ l ∈ s.launches, l.id < s.next) :
    ∀ l ∈ (s.receive f).launches, l.id < (s.receive f).next := by
  unfold ConnectionState.receive
  split
  · exact h
  · split
    · exact h
    · exact below_map (fun m => by split <;> rfl) h

theorem below_cancel (c : ConnectionConfig) (now : Time) (id : LaunchId) (s : ConnectionState)
    (h : ∀ l ∈ s.launches, l.id < s.next) : ∀ l ∈ (s.cancel c now id).launches, l.id < (s.cancel c now id).next := by
  unfold ConnectionState.cancel
  split
  · split
    · exact below_map (fun m => by split <;> rfl) h
    · exact h
  · exact h

theorem below_cut (cause : CutCause) (s : ConnectionState) (h : ∀ l ∈ s.launches, l.id < s.next) :
    ∀ l ∈ (s.cut cause).launches, l.id < (s.cut cause).next := by
  unfold ConnectionState.cut
  split
  · exact h
  · intro l mem
    exact below_map (g := RemoteLaunch.lose) (fun _ => rfl) h l mem

theorem below_tick (c : ConnectionConfig) (now : Time) (s : ConnectionState) (h : ∀ l ∈ s.launches, l.id < s.next) :
    ∀ l ∈ (s.tick c now).launches, l.id < (s.tick c now).next := by
  have e : ∀ l ∈ (s.expire c now).launches, l.id < (s.expire c now).next :=
    below_map (fun m => by split <;> rfl) h
  unfold ConnectionState.tick
  split
  · exact h
  · dsimp only
    split
    · exact below_cut _ _ e
    · exact e

theorem connection_next_launch (c : ConnectionConfig) (now : Time) (key : Key) (workspace : String) (timeout : Duration)
    (s : ConnectionState) :
    s.next ≤ (s.launch c now key workspace timeout).2.next ∧
      ∀ id, (s.launch c now key workspace timeout).1 = .sent id → id = s.next ∧ (s.launch c now key workspace timeout).2.next = id + 1 := by
  unfold ConnectionState.launch
  split
  · exact ⟨Nat.le_refl _, fun _ h => by simp at h⟩
  · split
    · exact ⟨Nat.le_refl _, fun _ h => by simp at h⟩
    · refine ⟨by simp, fun id h => ?_⟩
      simp only [LaunchAnswer.sent.injEq] at h
      exact ⟨h.symm, by simp [h]⟩

theorem connection_next_receive (f : Ended) (s : ConnectionState) : (s.receive f).next = s.next := by
  unfold ConnectionState.receive
  split
  · rfl
  · split <;> rfl

theorem connection_next_cancel (c : ConnectionConfig) (now : Time) (id : LaunchId) (s : ConnectionState) :
    (s.cancel c now id).next = s.next := by
  unfold ConnectionState.cancel
  split
  · split <;> rfl
  · rfl

theorem connection_next_cut (cause : CutCause) (s : ConnectionState) : (s.cut cause).next = s.next := by
  unfold ConnectionState.cut
  split <;> rfl

theorem connection_next_tick (c : ConnectionConfig) (now : Time) (s : ConnectionState) : (s.tick c now).next = s.next := by
  unfold ConnectionState.tick
  split
  · rfl
  · dsimp only
    split
    · exact connection_next_cut _ _
    · rfl

theorem callerOf_cons_other {w : Wire} {id id' : LaunchId} (c : Caller) (ne : id ≠ id') :
    ((id', c) :: w.callers).find? (·.1 == id) = w.callers.find? (·.1 == id) := by
  simp [Ne.symm ne]

theorem callerOf_lt {w : Wire} (numbered : w.Numbered) {id : LaunchId} {c : Caller} (found : w.callerOf id = some c) :
    id < w.connection.next := by
  unfold callerOf at found
  cases h : w.callers.find? (·.1 == id) with
  | none => simp [h] at found
  | some e =>
    have mem := List.mem_of_find?_eq_some h
    have same := List.find?_some h
    simp only [beq_iff_eq] at same
    exact same ▸ numbered.callers e mem

/-- A step keeps the sessions of the launches under their numbers, and keeps each one it had. -/
theorem _root_.Contraagent.WireStep.numbered {c : ConnectionConfig} {w w' : Wire} (step : WireStep c w w') (numbered : w.Numbered) :
    w'.Numbered ∧ ∀ id caller, w.callerOf id = some caller → w'.callerOf id = some caller := by
  cases step with
  | launch now key workspace timeout caller =>
    obtain ⟨grows, sent⟩ := connection_next_launch c now key workspace timeout w.connection
    have launches := below_launch c now key workspace timeout w.connection numbered.launches
    unfold launch
    generalize w.connection.launch c now key workspace timeout = res at grows sent launches
    obtain ⟨a, s⟩ := res
    cases a
    case sent id =>
      obtain ⟨is_next, after⟩ := sent id rfl
      simp only at grows launches is_next after ⊢
      refine ⟨⟨fun e mem => ?_, launches⟩, fun id' c' found => ?_⟩
      · simp only [List.mem_cons] at mem
        rcases mem with rfl | mem
        · show id < s.next
          rw [after]
          exact Nat.lt_succ_self id
        · rw [after, is_next]
          exact Nat.lt_succ_of_lt (numbered.callers e mem)
      · have lt := callerOf_lt numbered found
        unfold callerOf at found ⊢
        rw [callerOf_cons_other caller (by rw [is_next]; exact Nat.ne_of_lt lt)]
        exact found
    all_goals
      simp only at grows launches ⊢
      exact ⟨⟨fun e mem => Nat.lt_of_lt_of_le (numbered.callers e mem) grows, launches⟩, fun _ _ found => found⟩
  | receive f =>
    exact ⟨⟨fun e mem => by simpa [connection_next_receive] using numbered.callers e mem,
      below_receive f w.connection numbered.launches⟩, fun _ _ found => found⟩
  | cancel now id =>
    exact ⟨⟨fun e mem => by simpa [connection_next_cancel] using numbered.callers e mem,
      below_cancel c now id w.connection numbered.launches⟩, fun _ _ found => found⟩
  | cut cause =>
    exact ⟨⟨fun e mem => by simpa [connection_next_cut] using numbered.callers e mem,
      below_cut cause w.connection numbered.launches⟩, fun _ _ found => found⟩
  | tick now =>
    exact ⟨⟨fun e mem => by simpa [connection_next_tick] using numbered.callers e mem,
      below_tick c now w.connection numbered.launches⟩, fun _ _ found => found⟩
  | request id n req =>
    simp only [request]
    split
    · exact ⟨⟨numbered.callers, numbered.launches⟩, fun _ _ found => found⟩
    · exact ⟨⟨numbered.callers, numbered.launches⟩, fun _ _ found => found⟩
  | write => exact ⟨⟨numbered.callers, numbered.launches⟩, fun _ _ found => found⟩

theorem Follows.numbered {c : ConnectionConfig} {w w' : Wire} (f : Follows c w w') (numbered : w.Numbered) :
    w'.Numbered ∧ ∀ id caller, w.callerOf id = some caller → w'.callerOf id = some caller := by
  induction f with
  | refl => exact ⟨numbered, fun _ _ found => found⟩
  | step _ s ih =>
    obtain ⟨n', keep⟩ := ih
    obtain ⟨n'', keep'⟩ := s.numbered n'
    exact ⟨n'', fun id caller found => keep' id caller (keep id caller found)⟩

theorem Reachable.numbered {c : ConnectionConfig} {w : Wire} (r : Reachable c w) : w.Numbered :=
  (Follows.numbered r ⟨fun e mem => by simp at mem, fun l mem => by simp at mem⟩).1

theorem launch_parts (w : Wire) (c : ConnectionConfig) (now : Time) (key : Key) (workspace : String)
    (timeout : Duration) (caller : Caller) :
    (w.launch c now key workspace timeout caller).1 = (w.connection.launch c now key workspace timeout).1 ∧
      (w.launch c now key workspace timeout caller).2.connection = (w.connection.launch c now key workspace timeout).2 ∧
      ∀ id, (w.launch c now key workspace timeout caller).1 = .sent id →
        (w.launch c now key workspace timeout caller).2.callerOf id = some caller := by
  unfold launch
  generalize w.connection.launch c now key workspace timeout = res
  obtain ⟨a, s⟩ := res
  cases a <;> simp [callerOf]

theorem _root_.Contraagent.ConnectionState.launch_found {c : ConnectionConfig} {now : Time} {key : Key}
    {workspace : String} {timeout : Duration} {s : ConnectionState} (below : ∀ l ∈ s.launches, l.id < s.next)
    {id : LaunchId} (sent : (s.launch c now key workspace timeout).1 = .sent id) :
    ∃ l, (s.launch c now key workspace timeout).2.find id = some l ∧ l.key = key := by
  unfold ConnectionState.launch at sent ⊢
  by_cases closed : s.closed = true
  · simp [closed] at sent
  · cases h : s.launches.find? (ConnectionState.blocks key workspace) with
    | some l => simp [closed, h] at sent
    | none =>
      simp only [closed, h, Bool.false_eq_true, ↓reduceIte, LaunchAnswer.sent.injEq] at sent ⊢
      subst sent
      refine ⟨{ id := s.next, key := key, workspace := workspace, deadline := now + timeout + c.timeoutGrace }, ?_, rfl⟩
      unfold ConnectionState.find
      rw [List.find?_append, List.find?_eq_none.mpr (fun l mem => by
        simp only [beq_iff_eq]
        exact Nat.ne_of_lt (below l mem))]
      simp

/-- The session a launch is a round of is the one the run sent it with, in every later state. -/
theorem Follows.callerOf_launch {c : ConnectionConfig} {w w' : Wire} (r : Reachable c w) {now : Time} {key : Key}
    {workspace : String} {timeout : Duration} {caller : Caller} {id : LaunchId}
    (sent : (w.launch c now key workspace timeout caller).1 = .sent id)
    (later : Follows c (w.launch c now key workspace timeout caller).2 w') : w'.callerOf id = some caller :=
  (later.numbered (Reachable.numbered (Follows.step r (.launch w now key workspace timeout caller)))).2 id caller
    ((launch_parts w c now key workspace timeout caller).2.2 id sent)

/-- The connection takes a request of a launch as one of the task the run sent the launch of,
in every later state. -/
theorem Follows.requestOf_launch {c : ConnectionConfig} {w w' : Wire} (r : Reachable c w) {now : Time} {key : Key}
    {workspace : String} {timeout : Duration} {caller : Caller} {id : LaunchId}
    (sent : (w.launch c now key workspace timeout caller).1 = .sent id)
    (later : Follows c (w.launch c now key workspace timeout caller).2 w') {k : Key}
    (taken : w'.connection.requestOf id = some k) : k = key := by
  obtain ⟨same, conn, _⟩ := launch_parts w c now key workspace timeout caller
  rw [same] at sent
  obtain ⟨l, found, lkey⟩ := ConnectionState.launch_found r.numbered.launches sent
  rw [← conn] at found
  obtain ⟨l', found', keeps⟩ := later.keeps.launches id l found
  obtain ⟨_, ⟨l'', found'', _, key''⟩⟩ := ConnectionState.requestOf_some taken
  rw [found'] at found''
  simp only [Option.some.injEq] at found''
  subst found''
  rw [← key'', keeps.key, lkey]

/-! ### Replies -/

/-- What every reachable state holds of the replies the run wrote: each reports what the logs
hold. -/
def Backed (w : Wire) : Prop :=
  ∀ r ∈ w.replies, match r.of with
    | none => True
    | some (key, c) => r.reply.Recorded c (w.emitted key) (w.notices key)

theorem _root_.Contraagent.WireStep.backed {c : ConnectionConfig} {w w' : Wire} (step : WireStep c w w') (backed : w.Backed) : w'.Backed := by
  cases step with
  | launch now key workspace timeout caller =>
    simp only [launch]
    split <;> exact backed
  | receive => exact backed
  | cancel => exact backed
  | cut => exact backed
  | tick => exact backed
  | request id n req =>
    simp only [request]
    split
    · rename_i key caller _ _
      intro r mem
      simp only [List.mem_cons] at mem
      obtain ⟨xe, xn, he, hn, _, _⟩ := caller.handle_appends req (w.emitted key) (w.notices key)
      rcases mem with rfl | mem
      · simpa using caller.handle_recorded req (w.emitted key) (w.notices key)
      · have old := backed r mem
        revert old
        cases r.of with
        | none => intro _; trivial
        | some kc =>
          obtain ⟨k, c'⟩ := kc
          intro old
          by_cases e : k = key
          · subst e
            simp only [set_same]
            rw [he, hn]
            exact old.grow xe xn
          · simp only [set_other _ _ e]
            exact old
    · intro r mem
      simp only [List.mem_cons] at mem
      rcases mem with rfl | mem
      · trivial
      · exact backed r mem
  | write key e ns =>
    intro r mem
    have old := backed r mem
    revert old
    cases r.of with
    | none => intro _; trivial
    | some kc =>
      obtain ⟨k, c'⟩ := kc
      intro old
      by_cases same : k = key
      · subst same
        simp only [write, set_same]
        exact old.grow e ns
      · simp only [write, set_other _ _ same]
        exact old

theorem Follows.backed {c : ConnectionConfig} {w w' : Wire} (f : Follows c w w') (backed : w.Backed) : w'.Backed := by
  induction f with
  | refl => exact backed
  | step _ s ih => exact s.backed ih

/-- Every reply the run wrote reports what the logs hold: the number of a row only once the row
is in the task's emitted rows log, the number of a question once its life holds it, an answer
handed and notices handed only once the task's notices log records the handing, each as the
session the launch is a round of. -/
theorem Reachable.replied_recorded {c : ConnectionConfig} {w : Wire} (r : Reachable c w) :
    ∀ reply ∈ w.replies, ∀ key caller, reply.of = some (key, caller) →
      reply.reply.Recorded caller (w.emitted key) (w.notices key) := by
  intro reply mem key caller of
  have := Follows.backed r (fun _ mem => by simp at mem) reply mem
  rw [of] at this
  exact this

end Wire

/-- info: 'Contraagent.Wire.Reachable.replied_recorded' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Wire.Reachable.replied_recorded

end Contraagent
