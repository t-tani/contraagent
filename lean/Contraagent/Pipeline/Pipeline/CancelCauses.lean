import Contraagent.Pipeline.Pipeline.Unstarted

/-!
# What a resume makes of a cancel, by its cause

A row of the cancels log names the cause of its cancel (`CancelCause`), which follows from one rule of a
resume: a cancel that a flow call made after it had received a result that a resume redoes is `redone`,
and every other is `flow`. The rule holds alike of flow code's cancel of a task through what its task
call returned (`Pending.cancel(reason)`) and of the driver's cancel of a `Task.cancelUnawaited` task no
flow call waits for any more: the cause of each is the outside's answer (`PipelineEnv.cancelCause`),
for the description leaves out what reached a flow call, and the row records it (`cancelTask_cause`).
A resume redoes a deferred, failed or partial result, the result of a task declared
`on_resume="run_again"`, and a cancel of cause `redone`: as when a time box deferred a task, or a task
failed and flow code then cancelled another, or an `asyncio.TaskGroup` closed the flow call that
waited for the cancelled one.

The fate of a cancel at the next invocation follows from its cause alone, whatever else the run did:

- A cancel of cause `flow` holds in the next invocation with its reason (`flow_cancel_kept`), and so
  in every later one (`Reachable.cause_kept` within an invocation, `flow_cause_kept` at each resume): with
  `Reachable.cancelled_unstarted` and `Reachable.cancel_wins`, the task never starts again, and flow
  code gets the same cancel.
- A cancel of cause `redone` holds in the next invocation no more (`redone_cancel_lifted`): the run
  records no cancel of the key as that invocation begins, so it does not give the task from its
  record as cancelled (`cancelReplays`), it does not cancel it on the queue as it is queued (`drive`),
  and flow code gets no cancel of it (`Reachable.uncancelled`): a resume runs the task again, unless
  its own rule skips it (`resumeSkip`), as when its attempt ended ok. A task cancelled because its time
  box closed, because a failed sibling closed its group, or by flow code after a deferral or a failure
  reached it, runs again on a resume, which runs the deferred or failed task again too.

The next invocation is a resume of the run, or the first invocation of a new run that resumes from
it (`resume_from`, `taken`), which copies the cancels log whole and begins as the resume does: each
theorem holds of both, and so on a chain of runs, each of which resumes from the one before.

The theorems assume of the outside what the run's other theorems do.
-/

namespace Contraagent

namespace Cancels

/-- The cause of a key's first row stays as rows are appended after the rows. -/
theorem causeOf_append_some {rows : List CancelRow} {key : String} {cause : CancelCause}
    (some_ : causeOf rows key = some cause) (more : List CancelRow) : causeOf (rows ++ more) key = some cause := by
  unfold causeOf at some_ ⊢
  rw [List.find?_append]
  cases found : rows.find? (·.key == key) with
  | none => rw [found] at some_; cases some_
  | some row => rw [found] at some_; exact some_

theorem causeOf_append_none {rows : List CancelRow} {key : String} (none_ : reasonOf rows key = none)
    (more : List CancelRow) : causeOf (rows ++ more) key = causeOf more key := by
  unfold reasonOf at none_
  unfold causeOf
  rw [List.find?_append]
  simp only [Option.map_eq_none_iff] at none_
  rw [none_]
  rfl

end Cancels

namespace PipelineState

/-- Whether the cancel in force of the task of `key` is kept (`FlowDriver._cancel_kept`): its row is of cause
`flow`, so it holds in every later invocation. `false` when the cancel holds in its invocation only, or
when none is in force. -/
def cancelKept (s : PipelineState) (cfg : PipelineConfig) (key : Key) : Bool :=
  Cancels.causeOf (s.cancelsOf cfg) key == some .flow

/-- A cancel that records its row records it with the cause it was made of, the outside's answer for
flow code's (`Pending.cancel`, the step `cancelTask` of `Reachable`) and for the driver's of a task no
flow call waits for (`cancelOne`) alike (`PipelineEnv.cancelCause`). The row is the key's first in
force. -/
theorem cancelTask_cause {cfg : PipelineConfig} {s : PipelineState} (log : CancelsOk cfg s) (env : PipelineEnv)
    (key : Key) (reason : String) (cause : CancelCause) (none_ : s.cancelOf cfg key = none)
    (recorded : (s.cancelTask cfg env key reason cause).2 = .recorded) :
    Cancels.causeOf ((s.cancelTask cfg env key reason cause).1.cancelsOf cfg) key = some cause := by
  revert recorded
  unfold cancelTask
  split
  · rename_i found
    rw [none_] at found
    cases found
  split
  · intro no; cases no
  split
  · intro no; cases no
  split
  · intro no; cases no
  intro _
  have same : (({ s with cancels := s.cancels.add cfg key reason cause } : PipelineState).tellCancel cfg env key).cancelsOf cfg
      = ({ s with cancels := s.cancels.add cfg key reason cause } : PipelineState).cancelsOf cfg := by
    unfold cancelsOf cancelRows
    rw [tellCancel_cancels]
  dsimp only
  rw [same, cancelsOf_add log.ended, Cancels.inForce_add log.within key reason cause none_]
  unfold cancelOf cancelsOf at none_
  rw [Cancels.causeOf_append_none none_]
  simp [Cancels.causeOf]

/-- In every state an invocation reaches, the cause of a cancel in force as the invocation began stays
the cause of the key's first row in force: the invocation only appends rows. -/
theorem Reachable.cause_kept {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) {key : Key} {cause : CancelCause}
    (recorded : Cancels.causeOf (began.cancelsOf cfg) key = some cause) :
    Cancels.causeOf (s.cancelsOf cfg) key = some cause := by
  obtain ⟨more, is⟩ := h.cancels_grow
  rw [← is]
  exact Cancels.causeOf_append_some recorded more

/-- A cancel of cause `flow` holds in every later invocation. Of a key whose first row in force is of
cause `flow`, the cancel the run records as the next invocation begins is that one, with its reason. -/
theorem flow_cancel_kept {cfg : PipelineConfig} (s : PipelineState) {key : Key}
    (flow : Cancels.causeOf (s.cancelsOf cfg) key = some .flow) (env : PipelineEnv) (appending : Option TaskResult)
    (taken : Bool) : (s.resume cfg env appending taken).cancelOf cfg key = s.cancelOf cfg key := by
  show Cancels.reasonOf (Cancels.inForce (s.cancelRows cfg).length (s.cancelRows cfg)) key = _
  rw [Cancels.inForce_length]
  exact Cancels.reasonOf_kept_flow flow

/-- A cancel of cause `flow` stays of that cause as the next invocation begins: so it holds in that
invocation (`Reachable.cause_kept`), and again at the resume after it. -/
theorem flow_cause_kept {cfg : PipelineConfig} (s : PipelineState) {key : Key}
    (flow : Cancels.causeOf (s.cancelsOf cfg) key = some .flow) (env : PipelineEnv) (appending : Option TaskResult)
    (taken : Bool) : Cancels.causeOf ((s.resume cfg env appending taken).cancelsOf cfg) key = some .flow := by
  show Cancels.causeOf (Cancels.inForce (s.cancelRows cfg).length (s.cancelRows cfg)) key = _
  rw [Cancels.inForce_length]
  exact Cancels.causeOf_kept_flow flow

/-- A cancel that a flow call made after it had received a result that a resume redoes holds in its
invocation only. In every state an
invocation reaches, of a key whose first row in force is of cause `redone`, the run records no cancel
as the next invocation begins, and the resume does not give the task from its record as cancelled:
the task runs again, unless the resume's own rule skips it. -/
theorem redone_cancel_lifted {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) {key : Key} (redone : Cancels.causeOf (s.cancelsOf cfg) key = some .redone)
    (env : PipelineEnv) (appending : Option TaskResult) (taken : Bool) :
    (s.resume cfg env appending taken).cancelOf cfg key = none
      ∧ (s.resume cfg env appending taken).cancelReplays cfg key = false := by
  have none_ : Cancels.reasonOf (Cancels.kept (s.cancelRows cfg)) key = none :=
    Cancels.reasonOf_kept_redone h.cancelsOk.once redone
  refine ⟨?_, ?_⟩
  · show Cancels.reasonOf (Cancels.inForce (s.cancelRows cfg).length (s.cancelRows cfg)) key = none
    rw [Cancels.inForce_length]
    exact none_
  · have absent : ((Cancels.kept (s.cancelRows cfg)).map (·.key)).contains key = false := by
      cases found : ((Cancels.kept (s.cancelRows cfg)).map (·.key)).contains key with
      | false => rfl
      | true =>
        obtain ⟨row, inKept, same⟩ := List.mem_map.mp (List.elem_iff.mp found)
        exact absurd same (Cancels.reasonOf_none_iff.mp none_ row inKept)
    have replays : (s.resume cfg env appending taken).replays = (Cancels.kept (s.cancelRows cfg)).map (·.key) := rfl
    unfold cancelReplays
    rw [replays, absent]
    rfl

end PipelineState

/-- info: 'Contraagent.PipelineState.flow_cancel_kept' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.flow_cancel_kept

/-- info: 'Contraagent.PipelineState.redone_cancel_lifted' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.redone_cancel_lifted

/-- info: 'Contraagent.PipelineState.cancelTask_cause' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.cancelTask_cause

end Contraagent
