import Contraagent.Remote.Confine.Canary
import Contraagent.Remote.Connection.Safe

/-!
# The run sends a confined launch only to a worker that confines

C1, the run's part. The run's side of a worker reads the worker's hello before it sends any
launch on the connection, and then keeps it for the connection's life (`WirePlay`): any
methods of the connection (`ConnectionPlay.Follows`), and a confined launch, which `admits`
lets through only when the hello says the worker confines. A confined launch it does not
admit ends `launch_failed` without being sent, and is not retried; that is the runner's.

* `WirePlay.Reachable.confined_after_canary`: each confined launch the connection sent was sent
  to a worker whose hello said it confines.
* `WirePlay.Reachable.connection`: what the run's side does is a play of the connection, so
  every theorem of `Connection/Safe.lean` holds of it.
-/

namespace Contraagent

/-- The launch numbers an answer of `launch` sent. -/
def LaunchAnswer.sentIds : LaunchAnswer → List LaunchId
  | .sent id => [id]
  | _ => []

/-- One connection to a worker as the run's side keeps it: the worker's hello, the connection
with the time of its latest call, and the launches it sent confined. -/
structure WirePlay where
  hello : Hello
  play : ConnectionPlay
  confined : List LaunchId := []

namespace WirePlay

/-- One step: methods of the connection, or a confined launch that the hello admits. -/
inductive Step (c : ConnectionConfig) (w : WirePlay) : WirePlay → Prop
  | connection {q : ConnectionPlay} : ConnectionPlay.Follows c w.play q → Step c w { w with play := q }
  | confined (now : Time) (key : Key) (workspace : String) (timeout : Duration) :
      w.play.clock ≤ now → admits w.hello true = true →
      Step c w { w with
        play := { state := (w.play.state.launch c now key workspace timeout).2, clock := now }
        confined := (w.play.state.launch c now key workspace timeout).1.sentIds ++ w.confined }

/-- The plays that follow `w`. -/
inductive Follows (c : ConnectionConfig) (w : WirePlay) : WirePlay → Prop
  | refl : Follows c w w
  | step {q r : WirePlay} : Follows c w q → Step c q r → Follows c w r

/-- The plays that follow a new connection, once the worker said `hello`. -/
def Reachable (c : ConnectionConfig) (w : WirePlay) : Prop :=
  ∃ (hello : Hello) (clock : Time), Follows c { hello, play := { clock } } w

theorem Follows.keeps {c : ConnectionConfig} {w v : WirePlay} (f : Follows c w v) :
    v.hello = w.hello ∧ ConnectionPlay.Follows c w.play v.play ∧
      ∀ id ∈ v.confined, id ∈ w.confined ∨ v.hello.confines = true := by
  induction f with
  | refl => exact ⟨rfl, .refl, fun id mem => .inl mem⟩
  | step _ step ih =>
    obtain ⟨hello, follows, confined⟩ := ih
    cases step with
    | connection q => exact ⟨hello, follows.trans q, confined⟩
    | confined now key workspace timeout later admitted =>
      refine ⟨hello, .step follows later (.launch _ key workspace timeout), fun id mem => ?_⟩
      simp only [List.mem_append] at mem
      rcases mem with fresh | old
      · exact .inr (by simpa [admits] using admitted)
      · exact confined id old

/-- C1: each confined launch the connection sent was sent to a worker whose hello said it
confines: its canary passed. -/
theorem Reachable.confined_after_canary {c : ConnectionConfig} {w : WirePlay} (r : Reachable c w) {id : LaunchId}
    (mem : id ∈ w.confined) : w.hello.confines = true := by
  obtain ⟨_, _, f⟩ := r
  rcases (Follows.keeps f).2.2 id mem with none | c
  · cases none
  · exact c

/-- What the run's side does with a connection is a play of the connection. -/
theorem Reachable.connection {c : ConnectionConfig} {w : WirePlay} (r : Reachable c w) :
    ConnectionPlay.Reachable c w.play := by
  obtain ⟨_, clock, f⟩ := r
  exact ⟨clock, (Follows.keeps f).2.1⟩

end WirePlay

/-- info: 'Contraagent.WirePlay.Reachable.confined_after_canary' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms WirePlay.Reachable.confined_after_canary

end Contraagent
