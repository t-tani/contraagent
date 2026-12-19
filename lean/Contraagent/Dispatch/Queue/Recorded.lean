import Contraagent.Dispatch.Queue.Ended
import Contraagent.Dispatch.Queue.Told

/-!
# A finished result was reported as a result first

The queue finishes a result in one place (`reportEnd`), as its `finished` event. Of a result that is
not a skip, a deferral or a refused duplicate, it reports the result's end (`ended`) there, and that
end follows the result's `result` event, the call of `on_result` (`ResultFirst`). So in every state
the queue reaches, of every `finished` event of such a result, the log holds a `result` event of that
result (`Reachable.finished_recorded`): the run appends the attempt's journal row as the queue reports
the `result` event, before the result reaches the flow driver.
-/

namespace Contraagent

/-- Of a log whose ends follow their results, every `ended` event is of a skip or of a result the log
holds a `result` event of. -/
theorem ResultFirst.recorded : ∀ {log : List QueueEvent}, ResultFirst log → ∀ {r : TaskResult} {a : Nat},
    QueueEvent.ended r a ∈ log → r.stop = Stop.skipped ∨ ∃ a', QueueEvent.result r a' ∈ log
  | [], _, _, _, mem => nomatch mem
  | event :: rest, h, r, a, mem => by
    have tail : ResultFirst rest := by cases event <;> first | exact h.2 | exact h
    rcases List.mem_cons.mp mem with here | old
    · subst here
      rcases h.1 with skipped | ⟨a', below⟩
      · exact .inl skipped
      · exact .inr ⟨a', List.mem_cons_of_mem _ below⟩
    · rcases tail.recorded old with skipped | ⟨a', below⟩
      · exact .inl skipped
      · exact .inr ⟨a', List.mem_cons_of_mem _ below⟩

/-- In every state the queue reaches, of every result that finished and is not a skip, a deferral or a
refused duplicate (`TaskResult.unrecorded`), the log holds a `result` event of that result. -/
theorem Reachable.finished_recorded {cfg : QueueConfig} {s : QueueState} (h : Reachable cfg s) {r : TaskResult}
    (told : QueueEvent.finished r ∈ s.log) (recorded : ¬ r.unrecorded) : ∃ a, QueueEvent.result r a ∈ s.log := by
  have own : r.stop ≠ Stop.duplicateKey := fun dup => recorded (.inr (.inr dup))
  rcases h.finished_told told own with ⟨a, ended⟩ | ⟨deferred, _⟩
  · rcases h.endsRecorded.first.recorded ended with skipped | found
    · exact absurd (.inl skipped) recorded
    · exact found
  · exact absurd (.inr (.inl deferred)) recorded

/-- info: 'Contraagent.Reachable.finished_recorded' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Reachable.finished_recorded

end Contraagent
