import Contraagent.Dispatch.Flow.Results
import Contraagent.Dispatch.Flow.Calls

/-!
# Questions reach the flow code in order, and before their task's result

A task whose kind declares questions asks them while it runs. The driver gives the flow code each
question as the queue's poll finds it (`asked`), and, as the task's result comes, every question
the result counts that it did not give yet (`followUp`). Flow code reads them through an `Asks`
and answers each once (`answer`); the driver closes the questions nothing else will answer
(`closeQuestions`).

`SameAsks`: every call but those about the questions, `followUp`, `got` and the calls that end or
cancel flow calls leaves what the driver holds of the questions as it was; those say what they
change. In every record the driver reaches whose `resultKeys` hold no key twice, as in every run
(`PipelineState.Reachable.results_once`), `AsksAgree` holds (`Reachable.asksAgree`):

- every `Asks` gave the questions numbered 0, 1, … in the order they were asked, each once, from
  the first, and none that was not given (`Reachable.asks_in_order`);
- every question a result of its key counts was given to the flow code before the result: as the
  result came (`Reachable.asked_before_result`);
- an `Asks` that ended gave every question given, and its task's result was given
  (`Reachable.asks_ended_saw_all`); one that waits gave every question given and its task's
  result was not given, so a give of a question or of the result is what ends its wait, and the
  driver clears the mark then (`Reachable.asks_waiting`, `asked_feeds`, `got_ends_asks`);
- every question that got an answer was given, and got one answer only (`Reachable.answered_given`,
  `Reachable.answered_once`).

Every call but `asked`, `answer`, `closeQuestions` and `answerLost` keeps the questions noted
answered; the first three only add to them (`give_answered`, `followUp_answered`, `asked_answered`,
`answer_answered`, `closeQuestions_answered`): the run sends an answer only as the driver notes its
question, which `PipelineState.Reachable.answer_handed` rests on. `answerLost` takes back the mark of
one question whose answer the run could not write, and keeps every other (`answerLost_answered`).

A second answer, or one to a question flow code was not given, raises and changes nothing
(`answer_refused`); an `Asks` is read only in the flow call that created it (`nextAsk_refused`).
A question that comes while no flow call reads its task's questions is answered at once
(`asked_unread`). When nothing but an answer to a question may answer a flow call, the driver
closes every question of a task still to give its result that got no answer, and after that none
is unanswered (`closeQuestions_answers`); `closeStuck` closes no flow call while a task the driver
queued is still to give its result (`closeStuck_waits_for_open`), so the questions are closed before
any flow call that waits for their task (`Reachable.questions_before_calls`).
-/

namespace Contraagent

namespace FlowDriverState

/-! ## What a call leaves of the questions -/

/-- `t` holds what `s` holds of the questions: the questions given, the `Asks`, the id of the next
and the questions answered. -/
structure SameAsks (s t : FlowDriverState) : Prop where
  given : t.asksGiven = s.asksGiven
  made : t.asksMade = s.asksMade
  ids : t.asksIds = s.asksIds
  answered : t.answered = s.answered

theorem SameAsks.refl (s : FlowDriverState) : SameAsks s s := ⟨rfl, rfl, rfl, rfl⟩

theorem SameAsks.trans {s t u : FlowDriverState} (first : SameAsks s t) (second : SameAsks t u) : SameAsks s u :=
  ⟨second.given.trans first.given, second.made.trans first.made, second.ids.trans first.ids,
    second.answered.trans first.answered⟩

theorem enqueue_sameAsks (s : FlowDriverState) (key : Key) : SameAsks s (s.enqueue key) := by
  rcases enqueue_cases s key with ⟨eq, _⟩ | ⟨_, _, _, eq⟩ | ⟨_, _, _, eq⟩ <;> rw [eq] <;> exact ⟨rfl, rfl, rfl, rfl⟩

theorem create_sameAsks (s : FlowDriverState) (parent : Option FlowCallPath) : SameAsks s (s.create parent).1 := by
  cases parent <;> exact ⟨rfl, rfl, rfl, rfl⟩

theorem ownWaited_sameAsks (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) :
    SameAsks s (s.ownWaited call key) := by
  unfold FlowDriverState.ownWaited
  cases call with
  | none => exact SameAsks.refl s
  | some path => dsimp only; split <;> exact ⟨rfl, rfl, rfl, rfl⟩

theorem add_sameAsks (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) (cancellable : Bool) :
    SameAsks s (s.add call key cancellable) := by
  have created : SameAsks s (s.created call key cancellable) := by
    unfold FlowDriverState.created
    cases call with
    | none => exact SameAsks.refl s
    | some path => dsimp only; split <;> exact ⟨rfl, rfl, rfl, rfl⟩
  exact created.trans (enqueue_sameAsks _ key)

theorem wait_sameAsks (s : FlowDriverState) (call : Option FlowCallPath) (key : Key) : SameAsks s (s.wait call key).1 := by
  unfold FlowDriverState.wait
  have owned := ownWaited_sameAsks s call key
  split
  · exact owned
  · have waits : SameAsks (s.ownWaited call key) ((s.ownWaited call key).waiting call key) := by
      unfold FlowDriverState.waiting
      cases call <;> exact ⟨rfl, rfl, rfl, rfl⟩
    exact owned.trans (waits.trans (enqueue_sameAsks _ key))

theorem waited_sameAsks (s : FlowDriverState) (call : Option FlowCallPath) (stop : Stop) (past : Bool) :
    SameAsks s (s.waited call stop past).1 := by
  unfold FlowDriverState.waited
  cases call with
  | none => exact SameAsks.refl s
  | some path => dsimp only; split <;> exact ⟨rfl, rfl, rfl, rfl⟩

theorem emitted_sameAsks (s : FlowDriverState) (key : Key) : SameAsks s (s.emitted key) := by
  unfold FlowDriverState.emitted
  split <;> exact ⟨rfl, rfl, rfl, rfl⟩

theorem iterate_sameAsks (s : FlowDriverState) (call : FlowCallPath) (key : Key) : SameAsks s (s.iterate call key).1 :=
  (ownWaited_sameAsks s (some call) key).trans
    (SameAsks.trans (t := { s.ownWaited (some call) key with
      emittedRows := (s.ownWaited (some call) key).emittedRows
        ++ [{ id := (s.ownWaited (some call) key).emittedIds, key := key, call := call }],
      emittedIds := (s.ownWaited (some call) key).emittedIds + 1 }) ⟨rfl, rfl, rfl, rfl⟩ (enqueue_sameAsks _ key))

theorem nextRow_sameAsks (s : FlowDriverState) (call : FlowCallPath) (id : Nat) : SameAsks s (s.nextRow call id).1 := by
  rcases nextRow_cases s call id with eq | eq <;> rw [eq] <;> exact ⟨rfl, rfl, rfl, rfl⟩

theorem cancelTask_sameAsks (s : FlowDriverState) (key : Key) : SameAsks s (s.cancelTask key) := by
  rcases cancelTask_cases s key with ⟨_, eq⟩ | ⟨_, eq⟩ <;> rw [eq] <;> exact ⟨rfl, rfl, rfl, rfl⟩

theorem closeRows_sameAsks (s : FlowDriverState) (id : Nat) : SameAsks s (s.closeRows id) := by
  rcases closeRows_cases s id with eq | ⟨_, _, _, _, eq⟩ | ⟨rows, _, _, _, _, _, eq⟩ <;> rw [eq]
  · exact SameAsks.refl s
  · exact ⟨rfl, rfl, rfl, rfl⟩
  · exact SameAsks.trans (t := s.closedRows id) ⟨rfl, rfl, rfl, rfl⟩ (cancelTask_sameAsks _ _)

theorem cancelUnwaited_sameAsks (s : FlowDriverState) (key : Key) : SameAsks s (s.cancelUnwaited key) := by
  rcases cancelUnwaited_cases s key with eq | ⟨_, _, _, eq⟩ | ⟨_, _, _, eq⟩ <;> rw [eq]
  · exact SameAsks.refl s
  · exact ⟨rfl, rfl, rfl, rfl⟩
  · exact ⟨rfl, rfl, rfl, rfl⟩

theorem cancelEach_sameAsks (s : FlowDriverState) (keys : List Key) :
    SameAsks s (keys.foldl FlowDriverState.cancelUnwaited s) := by
  induction keys generalizing s with
  | nil => exact SameAsks.refl s
  | cons key rest ih => exact (cancelUnwaited_sameAsks s key).trans (ih _)

theorem setArrivals_sameAsks (s : FlowDriverState) (id : Nat) (change : Arrivals → Arrivals) :
    SameAsks s (s.setArrivals id change) := ⟨rfl, rfl, rfl, rfl⟩

theorem addSource_sameAsks (s : FlowDriverState) (id : Nat) (source : ArrivalSource) :
    SameAsks s (s.addSource id source) := by
  rcases addSource_cases s id source with eq | ⟨a, key, _, _, _, _, eq⟩ <;> rw [eq]
  · exact SameAsks.refl s
  · exact (setArrivals_sameAsks _ _ _).trans ((ownWaited_sameAsks _ _ _).trans (enqueue_sameAsks _ _))

theorem addEach_sameAsks (s : FlowDriverState) (id : Nat) (sources : List ArrivalSource) :
    SameAsks s (sources.foldl (fun t source => t.addSource id source) s) := by
  induction sources generalizing s with
  | nil => exact SameAsks.refl s
  | cons source rest ih => exact (addSource_sameAsks s id source).trans (ih _)

theorem arrivals_sameAsks (s : FlowDriverState) (call : FlowCallPath) (oracle : List ArrivalItem)
    (marks : List (Option ArrivalMark)) (sources : List ArrivalSource) : SameAsks s (s.arrivals call oracle marks sources).1 := by
  rcases arrivals_cases s call oracle marks sources with ⟨eq, _⟩ | ⟨found, _, eq⟩ <;> rw [eq]
  · exact SameAsks.refl s
  · exact SameAsks.trans (t := s.openArrivals call oracle marks found.arrivals) ⟨rfl, rfl, rfl, rfl⟩
      (addEach_sameAsks _ _ _)

theorem Advanced.sameAsks {s t : FlowDriverState} (step : Advanced s t) : SameAsks s t := by
  obtain ⟨_, _, _, _, rfl⟩ := step
  exact ⟨rfl, rfl, rfl, rfl⟩

theorem nextArrival_sameAsks (s : FlowDriverState) (env : ArrivalsEnv) (call : FlowCallPath) (id : Nat) :
    SameAsks s (s.nextArrival env call id).1 :=
  (nextArrival_advanced s env call id).sameAsks

theorem letGo_sameAsks (s : FlowDriverState) (key : Key) : SameAsks s (s.letGo key) := by
  rcases letGo_cases s key with eq | ⟨_, _, eq⟩ <;> rw [eq]
  · exact SameAsks.refl s
  · exact cancelTask_sameAsks s key

theorem letEach_sameAsks (s : FlowDriverState) (keys : List Key) : SameAsks s (keys.foldl FlowDriverState.letGo s) := by
  induction keys generalizing s with
  | nil => exact SameAsks.refl s
  | cons key rest ih => exact (letGo_sameAsks s key).trans (ih _)

theorem closeArrivals_sameAsks (s : FlowDriverState) (id : Nat) : SameAsks s (s.closeArrivals id) := by
  rcases closeArrivals_cases s id with eq | ⟨a, _, _, eq⟩ <;> rw [eq]
  · exact SameAsks.refl s
  · exact SameAsks.trans (t := s.closedArrivals a) ⟨rfl, rfl, rfl, rfl⟩ (letEach_sameAsks _ _)

theorem giveRow_sameAsks (s : FlowDriverState) (key : Key) : SameAsks s (s.giveRow key) := ⟨rfl, rfl, rfl, rfl⟩

theorem takeNext_sameAsks (s : FlowDriverState) : SameAsks s s.takeNext := by
  unfold FlowDriverState.takeNext
  split <;> exact ⟨rfl, rfl, rfl, rfl⟩

/-- What `endCall` does to the questions: the `Asks` of the flow call close, when it ran. -/
theorem endCall_asks (s : FlowDriverState) (call : FlowCallPath) (state : FlowCallState) :
    (s.endCall call state).asksGiven = s.asksGiven ∧ (s.endCall call state).asksIds = s.asksIds
      ∧ (s.endCall call state).answered = s.answered
      ∧ ((s.endCall call state).asksMade = s.asksMade ∨ (s.endCall call state).asksMade = closeAsksOf s.asksMade call) := by
  unfold FlowDriverState.endCall
  split
  · exact ⟨rfl, rfl, rfl, Or.inl rfl⟩
  · rename_i found _
    split
    · exact ⟨rfl, rfl, rfl, Or.inl rfl⟩
    · dsimp only
      split
      · have each := cancelEach_sameAsks
          { (s.setCall call fun c => { c with state := state }) with
            running := s.running - 1, emittedRows := closeRowsOf s.emittedRows call,
            arrivalsMade := closeArrivalsOf s.arrivalsMade call, asksMade := closeAsksOf s.asksMade call }
          (found.cancellable.mergeSort fun a b => decide (a ≤ b))
        exact ⟨each.given, each.ids, each.answered, Or.inr each.made⟩
      · exact ⟨rfl, rfl, rfl, Or.inr rfl⟩

/-! ## What holds of each `Asks` -/

/-- What holds of one `Asks` in a record the driver reaches: it gave the questions numbered below
`taken`, in order; no more than were given; while it waits, it is open, gave every question given,
and its task's result was not given; once it ended, it gave every question given and its task's
result was given. -/
structure AskAgree (s : FlowDriverState) (a : Asks) : Prop where
  inOrder : a.numbers = List.range a.taken
  within : a.taken ≤ s.asksGivenOf a.key
  waits : a.waiting = true → a.state = .«open» ∧ a.taken = s.asksGivenOf a.key ∧ s.isDone a.key = false
  ended : a.state = .ended → a.taken = s.asksGivenOf a.key ∧ s.isDone a.key = true

/-- What holds of the questions of a record: each `Asks` agrees (`AskAgree`); every question a
result counts was given; every question that got an answer was given, and none got two. -/
structure AsksAgree (s : FlowDriverState) : Prop where
  asks : ∀ a ∈ s.asksMade, AskAgree s a
  results : ∀ key, ∀ r ∈ s.resultsOf key, r.asked ≤ s.asksGivenOf key
  answered : ∀ q ∈ s.answered, q.2 < s.asksGivenOf q.1
  once : s.answered.Nodup

theorem AskAgree.transfer {s t : FlowDriverState} {a : Asks} (h : AskAgree s a)
    (given : ∀ k, t.asksGivenOf k = s.asksGivenOf k) (done : ∀ k, t.isDone k = s.isDone k) : AskAgree t a :=
  ⟨h.inOrder, by rw [given]; exact h.within, fun waits => by rw [given, done]; exact h.waits waits,
    fun ended => by rw [given, done]; exact h.ended ended⟩

theorem asksGivenOf_same {s t : FlowDriverState} (given : t.asksGiven = s.asksGiven) (key : Key) :
    t.asksGivenOf key = s.asksGivenOf key := by
  simp [asksGivenOf, given]

/-- A record whose `Asks` are those of `s`, each as it was, no longer waiting, or closed, with the
results and the questions given and answered as they were. -/
theorem AsksAgree.tame {s t : FlowDriverState} (h : AsksAgree s) (doneEq : t.done = s.done)
    (resultsEq : ∀ key, t.resultsOf key = s.resultsOf key)
    (given : t.asksGiven = s.asksGiven) (answered : t.answered = s.answered)
    (made : ∀ a ∈ t.asksMade, ∃ old ∈ s.asksMade,
      a = old ∨ a = { old with waiting := false } ∨ a = { old with state := .closed, waiting := false }) :
    AsksAgree t := by
  have gv := asksGivenOf_same given
  have done : ∀ k, t.isDone k = s.isDone k := fun k => by simp [isDone, doneEq]
  refine ⟨fun a mem => ?_, fun key r held => ?_, fun q mem => ?_, by rw [answered]; exact h.once⟩
  · obtain ⟨old, held, is⟩ := made a mem
    have agree := h.asks old held
    rcases is with rfl | rfl | rfl
    · exact agree.transfer gv done
    · exact ⟨agree.inOrder, by rw [gv]; exact agree.within, fun waits => by simp at waits,
        fun ended => by rw [gv, done]; exact agree.ended ended⟩
    · exact ⟨agree.inOrder, by rw [gv]; exact agree.within, fun waits => by simp at waits,
        fun ended => by simp at ended⟩
  · rw [resultsEq] at held
    rw [gv]; exact h.results key r held
  · rw [answered] at mem
    rw [gv]; exact h.answered q mem

theorem AsksAgree.same {s t : FlowDriverState} (h : AsksAgree s) (rows : SameRows s t) (asks : SameAsks s t) :
    AsksAgree t :=
  h.tame rows.done rows.resultsOf asks.given asks.answered fun a mem => ⟨a, asks.made ▸ mem, Or.inl rfl⟩

/-! ## Giving questions -/

/-- The questions given of each key after `raiseAsks`: of its key, at least `count`. -/
theorem asksGivenOf_raise (s : FlowDriverState) (key other : Key) (count : Nat) :
    (s.raiseAsks key count).asksGivenOf other = if other = key then max (s.asksGivenOf key) count else s.asksGivenOf other := by
  unfold raiseAsks
  by_cases le : count ≤ s.asksGivenOf key
  · simp only [le, ↓reduceIte]
    show s.asksGivenOf other = _
    split
    · rename_i same; subst same; omega
    · rfl
  · simp only [le, ↓reduceIte]
    unfold asksGivenOf at le ⊢
    split
    · rename_i same; subst same; simp; omega
    · rename_i differ
      simp only [List.lookup_cons]
      have miss : (other == key) = false := by simpa using differ
      rw [miss]
      rw [lookup_filter_ne _ differ]

theorem asksGivenOf_raise_le (s : FlowDriverState) (key other : Key) (count : Nat) :
    s.asksGivenOf other ≤ (s.raiseAsks key count).asksGivenOf other := by
  rw [asksGivenOf_raise]
  split
  · rename_i same; subst same; omega
  · exact Nat.le_refl _

/-- After `raiseAsks` of a key whose result was not given, every `Asks` still agrees: one that
waited for the next question of the key got it. -/
theorem raise_agree {s : FlowDriverState} (agree : ∀ a ∈ s.asksMade, AskAgree s a) (key : Key) (count : Nat)
    (undone : s.isDone key = false) :
    ∀ a ∈ (s.raiseAsks key count).asksMade, AskAgree (s.raiseAsks key count) a := by
  have done : ∀ k, (s.raiseAsks key count).isDone k = s.isDone k := fun _ => rfl
  have given := asksGivenOf_raise s key
  intro a mem
  by_cases le : count ≤ s.asksGivenOf key
  · have made : (s.raiseAsks key count).asksMade = s.asksMade := by simp [raiseAsks, le]
    rw [made] at mem
    have same : ∀ k, (s.raiseAsks key count).asksGivenOf k = s.asksGivenOf k := fun k => by
      rw [given]; split
      · rename_i is; subst is; omega
      · rfl
    have agreeA := agree a mem
    exact ⟨agreeA.inOrder, by rw [same]; exact agreeA.within, fun waits => by rw [same, done]; exact agreeA.waits waits,
      fun ended => by rw [same, done]; exact agreeA.ended ended⟩
  · have made : (s.raiseAsks key count).asksMade = feedAsks s.asksMade key (s.asksGivenOf key) := by
      simp [raiseAsks, le]
    rw [made] at mem
    unfold feedAsks at mem
    obtain ⟨old, held, is⟩ := List.mem_map.mp mem
    have agreeOld := agree old held
    split at is
    · rename_i fed
      simp only [Bool.and_eq_true, beq_iff_eq] at fed
      obtain ⟨⟨⟨isKey, opened⟩, _⟩, taken⟩ := fed
      subst is
      refine ⟨?_, ?_, fun waits => by simp at waits, fun ended => ?_⟩
      · show old.numbers ++ [old.taken] = List.range (old.taken + 1)
        rw [agreeOld.inOrder, List.range_succ]
      · show old.taken + 1 ≤ _
        rw [given]
        simp only [isKey, ↓reduceIte]
        omega
      · have : old.state = .ended := ended
        rw [opened] at this; cases this
    · rename_i notFed
      subst is
      have keyGiven : ∀ k, k ≠ key → (s.raiseAsks key count).asksGivenOf k = s.asksGivenOf k := fun k differ => by
        rw [given]; simp [differ]
      refine ⟨agreeOld.inOrder, Nat.le_trans agreeOld.within (asksGivenOf_raise_le s key old.key count),
        fun waits => ?_, fun ended => ?_⟩
      · obtain ⟨opened, taken, notDone⟩ := agreeOld.waits waits
        have differ : old.key ≠ key := by
          intro same
          apply notFed
          simp [same, opened, waits, taken]
        rw [keyGiven _ differ, done]
        exact ⟨opened, taken, notDone⟩
      · obtain ⟨taken, over⟩ := agreeOld.ended ended
        have differ : old.key ≠ key := by
          intro same; rw [same, undone] at over; cases over
        rw [keyGiven _ differ, done]
        exact ⟨taken, over⟩

/-- The queue finished a task whose result was not given: the result is kept, and every question
it counts is given. -/
theorem AsksAgree.followUp {s : FlowDriverState} (h : AsksAgree s) (replay : List (Key × Nat)) (r : FlowResult)
    (undone : s.isDone r.key = false) : AsksAgree (FlowDriverState.followUp replay s r) := by
  -- `followUp` keeps the result, then raises the questions given of its key.
  have shape : ∃ t : FlowDriverState, SameAsks s t ∧ t.done = s.done
      ∧ FlowDriverState.followUp replay s r = t.raiseAsks r.key r.asked := by
    unfold FlowDriverState.followUp
    split
    · refine ⟨_, ?_, ?_, rfl⟩
      · exact ⟨rfl, rfl, rfl, rfl⟩
      · rfl
    · refine ⟨_, ?_, ?_, rfl⟩
      · exact ⟨rfl, rfl, rfl, rfl⟩
      · rfl
  obtain ⟨t, same, done, is⟩ := shape
  have tGiven := asksGivenOf_same same.given
  have tDone : ∀ k, t.isDone k = s.isDone k := fun k => by simp [isDone, done]
  have given : ∀ k, (FlowDriverState.followUp replay s r).asksGivenOf k
      = if k = r.key then max (s.asksGivenOf r.key) r.asked else s.asksGivenOf k := fun k => by
    rw [is, asksGivenOf_raise, tGiven, tGiven]
  have isDone' : ∀ k, (FlowDriverState.followUp replay s r).isDone k = s.isDone k := fun k => by
    rw [is]; exact tDone k
  have grows : ∀ k, s.asksGivenOf k ≤ (FlowDriverState.followUp replay s r).asksGivenOf k := fun k => by
    rw [given]; split
    · rename_i same; subst same; omega
    · exact Nat.le_refl _
  refine ⟨fun a mem => ?_, fun key r' held => ?_, fun q mem => ?_, ?_⟩
  · rw [is] at mem ⊢
    have agreeT : ∀ a ∈ t.asksMade, AskAgree t a := fun a mem =>
      (h.asks a (same.made ▸ mem)).transfer tGiven tDone
    exact raise_agree agreeT r.key r.asked (by rw [tDone]; exact undone) a mem
  · rcases (followUp_resultsOf replay s r key r').mp held with old | ⟨rfl, its⟩
    · exact Nat.le_trans (h.results key r' old) (grows key)
    · rw [given]; simp only [← its, ↓reduceIte]; omega
  · have answered : (FlowDriverState.followUp replay s r).answered = s.answered := by rw [is]; exact same.answered
    rw [answered] at mem
    exact Nat.lt_of_lt_of_le (h.answered q mem) (grows q.1)
  · have answered : (FlowDriverState.followUp replay s r).answered = s.answered := by rw [is]; exact same.answered
    rw [answered]; exact h.once

/-- Every result the driver keeps or gave after a `give` is one it kept or gave before. -/
theorem give_resultsOf_sub (s : FlowDriverState) (key : Key) :
    ∀ r ∈ s.give.1.resultsOf key, r ∈ s.resultsOf key := by
  intro r held
  rcases give_cases s with ⟨first, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨result, _, _, _, _, eq⟩ | ⟨result, _, next, _, eq⟩
    <;> rw [eq] at held
  · obtain ⟨done, _, results, replayed, _⟩ := giveRow_frame { s with emittedKept := rest } first
    rwa [resultsOf_same (s := s) results replayed done] at held
  · exact held
  · obtain ⟨done, _, results, replayed, _⟩ := giveRow_frame s result.key
    rwa [resultsOf_same results replayed done] at held
  · obtain ⟨results, replayed, _⟩ := got_frame s.takeNext result
    obtain ⟨inList, its⟩ := mem_resultsOf.mp held
    refine mem_resultsOf.mpr ⟨?_, its⟩
    have taken : ∀ x, (x ∈ s.takeNext.results ∨ x ∈ s.takeNext.replayed.map (·.2.2)) →
        x ∈ s.results ∨ x ∈ s.replayed.map (·.2.2) := by
      intro x mem
      rcases takeNext_cases s next with ⟨rest, is, eqT⟩ | ⟨entry, mem', _, eqT⟩ <;> rw [eqT] at mem
      · rcases mem with inRest | inReplayed
        · exact Or.inl (by rw [is]; exact List.mem_cons_of_mem _ inRest)
        · exact Or.inr inReplayed
      · rcases mem with inResults | inReplayed
        · exact Or.inl inResults
        · obtain ⟨e, eMem, eIs⟩ := List.mem_map.mp inReplayed
          exact Or.inr (List.mem_map.mpr ⟨e, List.mem_of_mem_erase eMem, eIs⟩)
    have came : result ∈ s.results ∨ result ∈ s.replayed.map (·.2.2) := by
      rcases takeNext_cases s next with ⟨rest, is, _⟩ | ⟨entry, mem', is, _⟩
      · exact Or.inl (by rw [is]; exact List.mem_cons_self)
      · exact Or.inr (List.mem_map.mpr ⟨entry, mem', is⟩)
    have takenDone : s.takeNext.done = s.done := (takeNext_frame s).1
    rw [results, replayed] at inList
    rcases inList with inResults | inReplayed | inDone
    · exact (taken r (Or.inl inResults)).elim Or.inl (fun x => Or.inr (Or.inl x))
    · exact (taken r (Or.inr inReplayed)).elim Or.inl (fun x => Or.inr (Or.inl x))
    · rcases (got_cases s.takeNext result).2 with ⟨_, doneEq⟩ | ⟨_, doneEq⟩ <;> rw [doneEq, takenDone] at inDone
      · exact Or.inr (Or.inr inDone)
      · rcases List.mem_append.mp inDone with old | new
        · exact Or.inr (Or.inr (List.mem_filter.mp old).1)
        · rw [List.mem_singleton.mp new]
          exact came.elim Or.inl (fun x => Or.inr (Or.inl x))

/-- What `got` does to the questions: nothing, for a refused duplicate's result; else each open
`Asks` of the result's key that waits ends. -/
theorem got_asks (s : FlowDriverState) (result : FlowResult) :
    (s.got result).asksGiven = s.asksGiven ∧ (s.got result).answered = s.answered ∧ (s.got result).asksIds = s.asksIds
      ∧ ((result.stop = Stop.duplicateKey ∧ (s.got result).asksMade = s.asksMade ∧ (s.got result).done = s.done)
        ∨ (result.stop ≠ Stop.duplicateKey
          ∧ (s.got result).asksMade = s.asksMade.map (fun asks =>
              if asks.key == result.key && asks.state == .«open» && asks.waiting then
                { asks with state := .ended, waiting := false } else asks)
          ∧ (s.got result).done = s.done.filter (·.key != result.key) ++ [result])) := by
  unfold FlowDriverState.got
  split
  · rename_i duplicate
    exact ⟨rfl, rfl, rfl, Or.inl ⟨by simpa using duplicate, rfl, rfl⟩⟩
  · rename_i duplicate
    exact ⟨rfl, rfl, rfl, Or.inr ⟨by simpa using duplicate, rfl, rfl⟩⟩

/-- The flow code gets a row or a result: an `Asks` of the result's key that waited ends, with
every question given. -/
theorem AsksAgree.give {s : FlowDriverState} (h : AsksAgree s) : AsksAgree s.give.1 := by
  have sub := give_resultsOf_sub s
  rcases give_cases s with ⟨first, rest, _, eq⟩ | ⟨_, _, eq⟩ | ⟨result, _, _, _, _, eq⟩ | ⟨result, _, next, _, eq⟩
  · rw [eq] at sub ⊢
    obtain ⟨done, _, results, replayed, _⟩ := giveRow_frame { s with emittedKept := rest } first
    exact h.tame done (resultsOf_same (s := s) results replayed done) rfl rfl fun a mem => ⟨a, mem, Or.inl rfl⟩
  · rw [eq]; exact h
  · rw [eq] at sub ⊢
    obtain ⟨done, _, results, replayed, _⟩ := giveRow_frame s result.key
    exact h.tame done (resultsOf_same results replayed done) rfl rfl fun a mem => ⟨a, mem, Or.inl rfl⟩
  · rw [eq] at sub ⊢
    have taken := takeNext_sameAsks s
    have takenDone : s.takeNext.done = s.done := (takeNext_frame s).1
    obtain ⟨given, answered, _, cases⟩ := got_asks s.takeNext result
    have gv : ∀ k, (s.takeNext.got result).asksGivenOf k = s.asksGivenOf k := fun k => by
      rw [asksGivenOf_same given, asksGivenOf_same taken.given]
    have answered' : (s.takeNext.got result).answered = s.answered := answered.trans taken.answered
    refine ⟨fun a mem => ?_, fun key r held => ?_, fun q mem => ?_, by rw [answered']; exact h.once⟩
    · rcases cases with ⟨_, made, done⟩ | ⟨_, made, done⟩
      · rw [made, taken.made] at mem
        exact (h.asks a mem).transfer gv fun k => by simp [isDone, done, takenDone]
      · rw [made, taken.made] at mem
        obtain ⟨old, held, is⟩ := List.mem_map.mp mem
        have agree := h.asks old held
        have doneKey : (s.takeNext.got result).isDone result.key = true := by
          simp [isDone, done]
        have doneOther : ∀ k, k ≠ result.key → (s.takeNext.got result).isDone k = s.isDone k := fun k differ => by
          unfold isDone
          rw [done, takenDone, Bool.eq_iff_iff]
          simp only [List.any_eq_true, List.mem_append, List.mem_filter, List.mem_singleton, beq_iff_eq]
          constructor
          · rintro ⟨r, (⟨mem, _⟩ | rfl), its⟩
            · exact ⟨r, mem, its⟩
            · exact absurd its.symm differ
          · rintro ⟨r, mem, its⟩
            refine ⟨r, Or.inl ⟨mem, ?_⟩, its⟩
            simp only [bne_iff_ne, ne_eq]
            rw [its]; exact differ
        have stays : ∀ k, s.isDone k = true → (s.takeNext.got result).isDone k = true := fun k was => by
          by_cases same : k = result.key
          · rw [same]; exact doneKey
          · rw [doneOther k same]; exact was
        split at is
        · rename_i ends
          simp only [Bool.and_eq_true, beq_iff_eq] at ends
          obtain ⟨⟨isKey, opened⟩, waits⟩ := ends
          subst is
          obtain ⟨_, taken', _⟩ := agree.waits waits
          refine ⟨agree.inOrder, by rw [gv]; exact agree.within, fun waiting => by simp at waiting, fun _ => ?_⟩
          rw [gv]
          exact ⟨taken', by rw [isKey]; exact doneKey⟩
        · rename_i kept
          subst is
          refine ⟨agree.inOrder, by rw [gv]; exact agree.within, fun waits => ?_, fun ended => ?_⟩
          · obtain ⟨opened, taken', undone⟩ := agree.waits waits
            have differ : old.key ≠ result.key := fun same => kept (by simp [same, opened, waits])
            rw [gv, doneOther _ differ]
            exact ⟨opened, taken', undone⟩
          · obtain ⟨taken', over⟩ := agree.ended ended
            rw [gv]
            exact ⟨taken', stays _ over⟩
    · rw [gv]; exact h.results key r (sub key r held)
    · rw [answered'] at mem
      rw [gv]; exact h.answered q mem

/-- The queue's poll finds a question of a key: given at once, and answered at once when no
flow call reads the key's questions. -/
theorem AsksAgree.asked {s : FlowDriverState} (h : AsksAgree s) (key : Key) : AsksAgree (s.asked key).1 := by
  cases undone : s.isDone key
  · have done : ∀ k, (s.asked key).1.isDone k = (s.raiseAsks key (s.asksGivenOf key + 1)).isDone k := fun _ => rfl
    have given : ∀ k, (s.asked key).1.asksGivenOf k = (s.raiseAsks key (s.asksGivenOf key + 1)).asksGivenOf k := by
      intro k
      simp only [FlowDriverState.asked, undone, ↓reduceIte, Bool.false_eq_true]
      rfl
    have gv := asksGivenOf_raise s key
    have grows : ∀ k, s.asksGivenOf k ≤ (s.asked key).1.asksGivenOf k := fun k => by
      rw [given]; exact asksGivenOf_raise_le s key k _
    have made : (s.asked key).1.asksMade = (s.raiseAsks key (s.asksGivenOf key + 1)).asksMade := by
      simp only [FlowDriverState.asked, undone, ↓reduceIte, Bool.false_eq_true]
    refine ⟨fun a mem => ?_, fun k r held => ?_, fun q mem => ?_, ?_⟩
    · rw [made] at mem
      exact (raise_agree h.asks key _ undone a mem).transfer given done
    · exact Nat.le_trans (h.results k r held) (grows k)
    · simp only [FlowDriverState.asked, undone, Bool.false_or] at mem
      split at mem
      · exact Nat.lt_of_lt_of_le (h.answered q mem) (grows q.1)
      · rcases List.mem_append.mp mem with old | new
        · exact Nat.lt_of_lt_of_le (h.answered q old) (grows q.1)
        · rw [List.mem_singleton.mp new, given, gv]
          simp
    · simp only [FlowDriverState.asked, undone, Bool.false_or]
      split
      · exact h.once
      · refine List.nodup_append.mpr ⟨h.once, List.nodup_cons.mpr ⟨List.not_mem_nil, List.nodup_nil⟩, ?_⟩
        intro q mem q' new same
        rw [List.mem_singleton.mp new] at same
        subst same
        have := h.answered _ mem
        simp at this
  · have same : (s.asked key).1 = s := by simp [FlowDriverState.asked, undone]
    rw [same]; exact h

/-- Flow code begins to read the questions of a task: a new `Asks`, open, which gave nothing. -/
theorem AsksAgree.iterateAsks {s : FlowDriverState} (h : AsksAgree s) (call : FlowCallPath) (key : Key) :
    AsksAgree (s.iterateAsks call key).1 := by
  refine ⟨fun a mem => ?_, h.results, h.answered, h.once⟩
  rcases List.mem_append.mp mem with old | new
  · exact (h.asks a old).transfer (fun _ => rfl) (fun _ => rfl)
  · rw [List.mem_singleton.mp new]
    exact ⟨rfl, Nat.zero_le _, fun waits => by simp at waits, fun ended => by simp at ended⟩

/-- What asking for the next question does to an `Asks` that agrees. -/
theorem AskAgree.next {s : FlowDriverState} {a : Asks} (h : AskAgree s a) :
    AskAgree s (a.next (s.asksGivenOf a.key) (s.isDone a.key)).1 := by
  unfold Asks.next
  split
  · exact h
  · rename_i opened
    simp only [bne_iff_ne, ne_eq, Decidable.not_not] at opened
    split
    · rename_i fewer
      refine ⟨by simp [h.inOrder, List.range_succ], by simp; omega, fun waits => by simp at waits,
        fun ended => ?_⟩
      have : a.state = .ended := ended
      rw [opened] at this; cases this
    · rename_i more
      have taken : a.taken = s.asksGivenOf a.key := by have := h.within; omega
      split
      · rename_i over
        exact ⟨h.inOrder, h.within, fun waits => by simp at waits, fun _ => ⟨taken, over⟩⟩
      · rename_i notOver
        refine ⟨h.inOrder, h.within, fun _ => ⟨opened, taken, by simpa using notOver⟩, fun ended => ?_⟩
        have : a.state = .ended := ended
        rw [opened] at this; cases this

theorem AsksAgree.nextAsk {s : FlowDriverState} (h : AsksAgree s) (call : FlowCallPath) (id : Nat) :
    AsksAgree (s.nextAsk call id).1 := by
  refine ⟨fun a mem => ?_, h.results, h.answered, h.once⟩
  obtain ⟨old, held, is⟩ := List.mem_map.mp mem
  split at is
  · subst is; exact (h.asks old held).next.transfer (fun _ => rfl) (fun _ => rfl)
  · subst is; exact (h.asks old held).transfer (fun _ => rfl) (fun _ => rfl)

theorem AsksAgree.closeAsks {s : FlowDriverState} (h : AsksAgree s) (id : Nat) : AsksAgree (s.closeAsks id) := by
  refine h.tame rfl (fun _ => rfl) rfl rfl fun a mem => ?_
  obtain ⟨old, held, is⟩ := List.mem_map.mp mem
  split at is
  · exact ⟨old, held, Or.inr (Or.inr is.symm)⟩
  · exact ⟨old, held, Or.inl is.symm⟩

theorem AsksAgree.answer {s : FlowDriverState} (h : AsksAgree s) (key : Key) (number : Nat) :
    AsksAgree (s.answer key number).1 := by
  refine ⟨fun a mem => (h.asks a mem).transfer (fun _ => rfl) (fun _ => rfl), h.results, fun q mem => ?_, ?_⟩
  · simp only [FlowDriverState.answer] at mem
    split at mem
    · rename_i taken
      simp only [Bool.and_eq_true, decide_eq_true_eq, Bool.not_eq_true'] at taken
      rcases List.mem_append.mp mem with old | new
      · exact h.answered q old
      · rw [List.mem_singleton.mp new]; exact taken.1
    · exact h.answered q mem
  · simp only [FlowDriverState.answer]
    split
    · rename_i taken
      simp only [Bool.and_eq_true, decide_eq_true_eq, Bool.not_eq_true'] at taken
      refine List.nodup_append.mpr ⟨h.once, List.nodup_cons.mpr ⟨List.not_mem_nil, List.nodup_nil⟩, ?_⟩
      intro q mem q' new same
      rw [List.mem_singleton.mp new] at same
      subst same
      have := taken.2
      simp [mem] at this
    · exact h.once

/-- The run takes back the mark of a question whose answer it could not write: every question
still noted answered was noted before, so it was given, and none is noted twice. -/
theorem AsksAgree.answerLost {s : FlowDriverState} (h : AsksAgree s) (key : Key) (number : Nat) :
    AsksAgree (s.answerLost key number) :=
  ⟨fun a mem => (h.asks a mem).transfer (fun _ => rfl) (fun _ => rfl), h.results,
    fun q mem => h.answered q (List.mem_of_mem_erase mem), h.once.erase _⟩

/-- The questions of `key` the driver closes are given, and got no answer. -/
theorem mem_unanswered {s : FlowDriverState} {key : Key} {n : Nat} (mem : n ∈ s.unanswered key) :
    n < s.asksGivenOf key ∧ (key, n) ∉ s.answered := by
  unfold unanswered at mem
  obtain ⟨range, fresh⟩ := List.mem_filter.mp mem
  exact ⟨List.mem_range.mp range, by simpa using fresh⟩

theorem unanswered_nodup (s : FlowDriverState) (key : Key) : (s.unanswered key).Nodup :=
  (List.nodup_range).filter _

/-- The questions closed of the keys of `keys`, no key twice, each once. -/
theorem closing_nodup (s : FlowDriverState) :
    ∀ keys : List Key, keys.Nodup → (keys.flatMap fun key => (s.unanswered key).map (key, ·)).Nodup := by
  intro keys
  induction keys with
  | nil => intro _; exact List.nodup_nil
  | cons key rest ih =>
    intro once
    obtain ⟨fresh, restOnce⟩ := List.nodup_cons.mp once
    rw [List.flatMap_cons]
    have mapped : ((s.unanswered key).map (key, ·)).Nodup := by
      unfold List.Nodup
      rw [List.pairwise_map]
      exact (unanswered_nodup s key).imp fun ne eq => ne (Prod.mk.inj eq).2
    refine List.nodup_append.mpr ⟨mapped, ih restOnce, ?_⟩
    intro q mem q' mem' same
    subst same
    obtain ⟨_, _, rfl⟩ := List.mem_map.mp mem
    obtain ⟨other, held, inOther⟩ := List.mem_flatMap.mp mem'
    obtain ⟨_, _, its⟩ := List.mem_map.mp inOther
    exact fresh (by rw [(Prod.mk.inj its).1] at held; exact held)

/-- The driver closes the questions nothing else will answer: of keys that occur once among the
open ones. -/
theorem AsksAgree.closeQuestions {s : FlowDriverState} (h : AsksAgree s) (ready : Bool) (once : s.«open».Nodup) :
    AsksAgree (s.closeQuestions ready).1 := by
  refine ⟨fun a mem => (h.asks a mem).transfer (fun _ => rfl) (fun _ => rfl), h.results, fun q mem => ?_, ?_⟩
  · simp only [FlowDriverState.closeQuestions] at mem
    rcases List.mem_append.mp mem with old | new
    · exact h.answered q old
    · split at new
      · cases new
      · obtain ⟨key, _, inKey⟩ := List.mem_flatMap.mp new
        obtain ⟨n, held, rfl⟩ := List.mem_map.mp inKey
        exact (mem_unanswered held).1
  · simp only [FlowDriverState.closeQuestions]
    split
    · simpa using h.once
    · refine List.nodup_append.mpr ⟨h.once, closing_nodup s _ once, ?_⟩
      intro q mem q' new same
      subst same
      obtain ⟨key, _, inKey⟩ := List.mem_flatMap.mp new
      obtain ⟨n, held, rfl⟩ := List.mem_map.mp inKey
      exact (mem_unanswered held).2 mem

/-- `Asks` of some flow calls no longer wait. -/
theorem unwaitAsks_made (made : List Asks) (affected : FlowCallPath → Bool) :
    ∀ a ∈ unwaitAsks made affected, ∃ old ∈ made,
      a = old ∨ a = { old with waiting := false } ∨ a = { old with state := .closed, waiting := false } := by
  intro a mem
  obtain ⟨old, held, is⟩ := List.mem_map.mp mem
  split at is
  · exact ⟨old, held, Or.inr (Or.inl is.symm)⟩
  · exact ⟨old, held, Or.inl is.symm⟩

theorem closeAsksOf_made (made : List Asks) (call : FlowCallPath) :
    ∀ a ∈ closeAsksOf made call, ∃ old ∈ made,
      a = old ∨ a = { old with waiting := false } ∨ a = { old with state := .closed, waiting := false } := by
  intro a mem
  obtain ⟨old, held, is⟩ := List.mem_map.mp mem
  split at is
  · exact ⟨old, held, Or.inr (Or.inr is.symm)⟩
  · exact ⟨old, held, Or.inl is.symm⟩

theorem AsksAgree.cancelled {s : FlowDriverState} (h : AsksAgree s) (call : FlowCallPath) :
    AsksAgree (s.cancelled call) :=
  h.tame rfl (fun _ => rfl) rfl rfl fun a mem => unwaitAsks_made s.asksMade (· == call) a mem

theorem AsksAgree.closeStuck {s : FlowDriverState} (h : AsksAgree s) (ready : Bool) :
    AsksAgree (s.closeStuck ready).1 := by
  unfold FlowDriverState.closeStuck
  split
  · exact h
  · exact h.tame rfl (fun _ => rfl) rfl rfl fun a mem => unwaitAsks_made s.asksMade _ a mem

theorem AsksAgree.cancelRest {s : FlowDriverState} (h : AsksAgree s) : AsksAgree s.cancelRest :=
  h.tame rfl (fun _ => rfl) rfl rfl fun a mem => unwaitAsks_made s.asksMade (fun _ => true) a mem

theorem AsksAgree.endCall {s : FlowDriverState} (h : AsksAgree s) (call : FlowCallPath) (state : FlowCallState) :
    AsksAgree (s.endCall call state) := by
  obtain ⟨given, _, answered, made⟩ := endCall_asks s call state
  have frame := endCall_frame s call state
  refine h.tame frame.done frame.toSameRows.resultsOf given answered fun a mem => ?_
  rcases made with same | closed
  · exact ⟨a, same ▸ mem, Or.inl rfl⟩
  · rw [closed] at mem; exact closeAsksOf_made _ _ a mem

theorem AsksAgree.ended {s : FlowDriverState} (h : AsksAgree s) (call : FlowCallPath) (how : TaskEnd) :
    AsksAgree (s.ended call how).1 := by
  unfold FlowDriverState.ended
  split
  · exact h
  · split
    · exact h
    · exact h.endCall _ _

theorem AsksAgree.closeEach {s : FlowDriverState} (h : AsksAgree s) (paths : List FlowCallPath) :
    AsksAgree (paths.foldl (fun s path => s.endCall path .closed) s) := by
  induction paths generalizing s with
  | nil => exact h
  | cons path rest ih => exact ih (h.endCall path .closed)

theorem AsksAgree.endStuck {s : FlowDriverState} (h : AsksAgree s) (ready : Bool) : AsksAgree (s.endStuck ready) := by
  have cleared : AsksAgree { s with stuck := [] } := h.same ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩ ⟨rfl, rfl, rfl, rfl⟩
  unfold FlowDriverState.endStuck
  split
  · exact cleared
  · exact cleared.closeEach _

theorem AsksAgree.closeRest {s : FlowDriverState} (h : AsksAgree s) : AsksAgree s.closeRest :=
  h.closeEach _

/-! ## Every record the driver reaches -/

/-- In every record the driver reaches whose `resultKeys` hold no key twice, the questions agree
(`AsksAgree`). -/
theorem Reachable.asksAgree {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s)
    (once : s.resultKeys.Nodup) : AsksAgree s := by
  revert once
  have same : ∀ {s t : FlowDriverState}, (s.resultKeys.Nodup → AsksAgree s) → SameRows s t → SameAsks s t →
      t.resultKeys.Nodup → AsksAgree t := fun ih frame asks once =>
    (ih (frame.resultKeys ▸ once)).same frame asks
  have tamed : ∀ {s t : FlowDriverState}, (s.resultKeys.Nodup → AsksAgree s) → SameRows s t →
      (AsksAgree s → AsksAgree t) → t.resultKeys.Nodup → AsksAgree t := fun ih frame step once =>
    step (ih (frame.resultKeys ▸ once))
  induction h with
  | start =>
    intro _
    refine ⟨fun _ mem => (nomatch mem), fun _ _ held => ?_, fun _ mem => (nomatch mem), List.nodup_nil⟩
    cases held
  | createTop _ ih => exact same ih (create_frame _ none).toSameRows (create_sameAsks _ none)
  | create up _ _ ih => exact same ih (create_frame _ _).toSameRows (create_sameAsks _ _)
  | add call key cancellable _ ih => exact same ih (add_frame _ call key cancellable).toSameRows (add_sameAsks _ _ _ _)
  | wait call key _ ih => exact same ih (wait_frame _ call key).toSameRows (wait_sameAsks _ _ _)
  | waited call stop past _ ih => exact same ih (waited_frame _ call stop past).toSameRows (waited_sameAsks _ _ _ _)
  | @followUp s result reached ih =>
    intro once
    have both := (followUp_resultKeys replay s result).nodup_iff.mp once
    rw [List.nodup_append] at both
    obtain ⟨before, _, apart⟩ := both
    have fresh : result.key ∉ s.resultKeys := fun mem => apart _ mem _ List.mem_cons_self rfl
    refine (ih before).followUp replay result ?_
    cases over : s.isDone result.key
    · rfl
    · obtain ⟨other, held, its⟩ := List.any_eq_true.mp over
      have given := reached.done_given other held
      rw [beq_iff_eq.mp its] at given
      exact absurd (List.mem_append_left _ (List.mem_append_left _ given)) fresh
  | @give s _ ih =>
    intro once
    exact (ih ((give_resultKeys s).nodup_iff.mp once)).give
  | cancelled call _ ih => exact tamed ih (cancelled_frame _ call).toSameRows (·.cancelled call)
  | ended call how _ ih => exact tamed ih (ended_frame _ call how).toSameRows (·.ended call how)
  | attach _ ih => exact same ih ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩ ⟨rfl, rfl, rfl, rfl⟩
  | closeStuck ready _ ih => exact tamed ih (closeStuck_frame _ ready).toSameRows (·.closeStuck ready)
  | endStuck ready _ ih => exact tamed ih (endStuck_frame _ ready).toSameRows (·.endStuck ready)
  | cancelRest _ ih => exact tamed ih ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩ (·.cancelRest)
  | closeRest _ ih => exact tamed ih (closeEach_frame _ _).toSameRows (·.closeRest)
  | @emitted s key _ ih =>
    intro once
    have asks := emitted_sameAsks s key
    have frame := (emitted_frame s key).2
    exact (ih (emitted_resultKeys s key ▸ once)).tame frame.done
      (fun k => resultsOf_same frame.results frame.replayed frame.done k) asks.given asks.answered
      fun a mem => ⟨a, asks.made ▸ mem, Or.inl rfl⟩
  | @iterate s call key _ ih => exact same ih (iterate_frame s call key).1 (iterate_sameAsks _ _ _)
  | nextRow call id _ ih => exact same ih (nextRow_frame _ call id).toSameRows (nextRow_sameAsks _ _ _)
  | closeRows id _ ih => exact same ih (closeRows_frame _ id).toSameRows (closeRows_sameAsks _ _)
  | arrivals call oracle marks sources _ ih =>
    exact same ih (arrivals_frame _ call oracle marks sources).toSameRows (arrivals_sameAsks _ _ _ _ _)
  | addSource id source _ ih => exact same ih (addSource_frame _ id source).toSameRows (addSource_sameAsks _ _ _)
  | nextArrival env call id _ ih =>
    exact same ih (nextArrival_frame _ env call id).toSameRows (nextArrival_sameAsks _ _ _ _)
  | closeArrivals id _ ih => exact same ih (closeArrivals_frame _ id).toSameRows (closeArrivals_sameAsks _ _)
  | started key _ ih => exact same ih (started_frame _ key).toSameRows ⟨rfl, rfl, rfl, rfl⟩
  | asked key _ ih => exact tamed ih (AsksOnly.frame (asked_only _ key)).toSameRows (·.asked key)
  | iterateAsks call key _ ih =>
    exact tamed ih (AsksOnly.frame (iterateAsks_only _ call key)).toSameRows (·.iterateAsks call key)
  | nextAsk call id _ ih => exact tamed ih (AsksOnly.frame (nextAsk_only _ call id)).toSameRows (·.nextAsk call id)
  | closeAsks id _ ih => exact tamed ih (AsksOnly.frame (closeAsks_only _ id)).toSameRows (·.closeAsks id)
  | answer key number _ ih => exact tamed ih (AsksOnly.frame (answer_only _ key number)).toSameRows (·.answer key number)
  | answerLost key number _ ih => exact tamed ih (AsksOnly.frame (answerLost_only _ key number)).toSameRows (·.answerLost key number)
  | @closeQuestions s ready reached ih =>
    have keys := reached.keys
    have openOnce : s.«open».Nodup := by
      rw [keys.opened]; exact keys.once.filter _
    exact tamed ih (AsksOnly.frame (closeQuestions_only _ ready)).toSameRows (·.closeQuestions ready openOnce)

/-! ## What holds of the questions -/

/-- Every `Asks` gave the questions numbered 0, 1, … below what it took, each once, in the order
they were asked, and no question that was not given to the flow code. -/
theorem Reachable.asks_in_order {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s)
    (once : s.resultKeys.Nodup) : ∀ a ∈ s.asksMade, a.numbers = List.range a.taken ∧ a.taken ≤ s.asksGivenOf a.key :=
  fun a mem => ⟨((h.asksAgree once).asks a mem).inOrder, ((h.asksAgree once).asks a mem).within⟩

/-- Every question a result counts was given to the flow code as the result came, before the flow
code is given the result. -/
theorem Reachable.asked_before_result {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s)
    (once : s.resultKeys.Nodup) : ∀ key, ∀ r ∈ s.resultsOf key, r.asked ≤ s.asksGivenOf key :=
  (h.asksAgree once).results

/-- An `Asks` that ended gave every question given to the flow code, in order, and its task's
result was given. -/
theorem Reachable.asks_ended_saw_all {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s)
    (once : s.resultKeys.Nodup) :
    ∀ a ∈ s.asksMade, a.state = .ended → a.numbers = List.range (s.asksGivenOf a.key) ∧ s.isDone a.key = true := by
  intro a mem ended
  have agree := (h.asksAgree once).asks a mem
  obtain ⟨taken, over⟩ := agree.ended ended
  exact ⟨by rw [agree.inOrder, taken], over⟩

/-- An `Asks` that waits is open, gave every question given, and its task's result was not given:
a wait whose question or whose result came carries no waiting mark. -/
theorem Reachable.asks_waiting {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s)
    (once : s.resultKeys.Nodup) :
    ∀ a ∈ s.asksMade, a.waiting = true →
      a.state = .«open» ∧ a.taken = s.asksGivenOf a.key ∧ s.isDone a.key = false :=
  fun a mem => ((h.asksAgree once).asks a mem).waits

/-- A question given clears the waiting mark of every `Asks` of its key. -/
theorem asked_feeds {s : FlowDriverState} (h : AsksAgree s) (key : Key) (undone : s.isDone key = false) :
    ∀ a ∈ (s.asked key).1.asksMade, a.key = key → a.waiting = false := by
  intro a mem its
  have made : (s.asked key).1.asksMade = feedAsks s.asksMade key (s.asksGivenOf key) := by
    simp [FlowDriverState.asked, undone, raiseAsks]
    intro; omega
  rw [made] at mem
  obtain ⟨old, held, is⟩ := List.mem_map.mp mem
  split at is
  · rw [← is]
  · rename_i notFed
    rw [← is] at its ⊢
    cases waits : old.waiting
    · rfl
    · obtain ⟨opened, taken, _⟩ := (h.asks old held).waits waits
      exact absurd (by simp [its, opened, waits, taken]) notFed

/-- The flow code given a result clears the waiting mark of every `Asks` of its key. -/
theorem got_ends_asks (s : FlowDriverState) (result : FlowResult) (own : result.stop ≠ Stop.duplicateKey) :
    ∀ a ∈ (s.got result).asksMade, a.key = result.key → a.state = .«open» → a.waiting = false := by
  obtain ⟨_, _, _, cases⟩ := got_asks s result
  rcases cases with ⟨duplicate, _⟩ | ⟨_, made, _⟩
  · exact absurd duplicate own
  · intro a mem its opened
    rw [made] at mem
    obtain ⟨old, _, is⟩ := List.mem_map.mp mem
    split at is
    · rw [← is] at opened; simp at opened
    · rename_i kept
      rw [← is] at its opened ⊢
      cases waits : old.waiting
      · rfl
      · exact absurd (by simp [its, opened, waits]) kept

/-- Every question that got an answer was given to the flow code. -/
theorem Reachable.answered_given {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s)
    (once : s.resultKeys.Nodup) : ∀ q ∈ s.answered, q.2 < s.asksGivenOf q.1 :=
  (h.asksAgree once).answered

/-- No question got two answers. -/
theorem Reachable.answered_once {replay : List (Key × Nat)} {s : FlowDriverState} (h : Reachable replay s)
    (once : s.resultKeys.Nodup) : s.answered.Nodup :=
  (h.asksAgree once).once

/-- An answer to a question that got one, or that the flow code was not given, is refused and
changes nothing. -/
theorem answer_refused (s : FlowDriverState) (key : Key) (number : Nat)
    (refused : (key, number) ∈ s.answered ∨ s.asksGivenOf key ≤ number) : s.answer key number = (s, false) := by
  have no : (decide (number < s.asksGivenOf key) && !s.answered.contains (key, number)) = false := by
    rcases refused with held | far
    · simp [held]
    · simp; omega
  simp only [FlowDriverState.answer, no, Bool.false_eq_true, ↓reduceIte]

/-- An answer to a question given that got none is taken, once. -/
theorem answer_taken (s : FlowDriverState) (key : Key) (number : Nat) (given : number < s.asksGivenOf key)
    (fresh : (key, number) ∉ s.answered) :
    s.answer key number = ({ s with answered := s.answered ++ [(key, number)] }, true) := by
  have yes : (decide (number < s.asksGivenOf key) && !s.answered.contains (key, number)) = true := by
    simp [given, fresh]
  simp only [FlowDriverState.answer, yes, ↓reduceIte]

/-- An `Asks` is read only in the flow call that created it: in another, the read is refused, and
no `Asks` of another flow call changes. -/
theorem nextAsk_refused (s : FlowDriverState) (call : FlowCallPath) (id : Nat) {a : Asks}
    (found : s.asksMade.find? (·.id == id) = some a) (other : a.call ≠ call) :
    (s.nextAsk call id).2 = .refused
      ∧ ∀ b ∈ s.asksMade, b.call ≠ call → b ∈ (s.nextAsk call id).1.asksMade := by
  refine ⟨?_, fun b mem differ => ?_⟩
  · simp [FlowDriverState.nextAsk, found, other]
  · refine List.mem_map.mpr ⟨b, mem, ?_⟩
    have : (b.id == id && b.call == call) = false := by simp [differ]
    simp [this]

/-- A question that comes while no flow call reads the questions of its task is answered at once. -/
theorem asked_unread (s : FlowDriverState) (key : Key) (undone : s.isDone key = false) (unread : s.readsAsks key = false) :
    (s.asked key).2 = true ∧ (key, s.asksGivenOf key) ∈ (s.asked key).1.answered := by
  simp [FlowDriverState.asked, undone, unread]

/-! ## No flow call waits for an answer nothing will give -/

/-- When nothing but an answer to a question may answer a flow call, every question of a task the
driver queued that is still to give its result gets an answer: none of them is left with none. -/
theorem closeQuestions_answers (s : FlowDriverState) (ready : Bool) (quiet : s.answerableBesides ready = false) :
    ∀ key ∈ s.«open», (s.closeQuestions ready).1.unanswered key = [] := by
  intro key held
  rw [List.eq_nil_iff_forall_not_mem]
  intro n mem
  obtain ⟨range, fresh⟩ := List.mem_filter.mp mem
  have answered : (s.closeQuestions ready).1.answered
      = s.answered ++ s.«open».flatMap (fun key => (s.unanswered key).map (key, ·)) := by
    simp [FlowDriverState.closeQuestions, quiet]
  have inNew : (key, n) ∈ (s.closeQuestions ready).1.answered := by
    rw [answered]
    by_cases old : (key, n) ∈ s.answered
    · exact List.mem_append_left _ old
    · refine List.mem_append_right _ (List.mem_flatMap.mpr ⟨key, held, List.mem_map.mpr ⟨n, ?_, rfl⟩⟩)
      exact List.mem_filter.mpr ⟨range, by simpa using old⟩
  simp [inNew] at fresh

/-- Nothing changes the questions while something but an answer may answer a flow call. -/
theorem closeQuestions_quiet (s : FlowDriverState) (ready : Bool) (loud : s.answerableBesides ready = true) :
    s.closeQuestions ready = (s, []) := by
  simp [FlowDriverState.closeQuestions, loud]

/-- `closeStuck` closes no flow call while a task the driver queued is still to give its result. -/
theorem closeStuck_waits_for_open (s : FlowDriverState) (ready : Bool) (waiting : s.«open» ≠ []) :
    s.closeStuck ready = (s, false) := by
  have : s.answerable ready = true := by
    unfold answerable
    cases hs : s.«open» with
    | nil => exact absurd hs waiting
    | cons _ _ => simp
  simp [FlowDriverState.closeStuck, this]

/-- No flow call waits for an answer nothing will give. When every flow call waits and every task
the driver queued that is still to give its result waits for answers to its questions, and one of
them has a question with no answer: `closeStuck` closes no flow call, and the driver closes every
question of those tasks, so that their waits end, after which a flow call that waits for one of
those tasks is answered by its result, not closed. -/
theorem questions_before_calls (s : FlowDriverState) (ready : Bool) (quiet : s.answerableBesides ready = false)
    (asking : ∃ key ∈ s.«open», s.unanswered key ≠ []) :
    s.closeStuck ready = (s, false)
      ∧ (s.closeQuestions ready).2 ≠ []
      ∧ ∀ key ∈ s.«open», (s.closeQuestions ready).1.unanswered key = [] := by
  obtain ⟨key, held, some⟩ := asking
  refine ⟨closeStuck_waits_for_open s ready (fun empty => by rw [empty] at held; cases held), ?_,
    closeQuestions_answers s ready quiet⟩
  simp only [FlowDriverState.closeQuestions, quiet, Bool.false_eq_true, ↓reduceIte]
  intro empty
  rw [List.flatMap_eq_nil_iff] at empty
  have := empty key held
  rw [List.map_eq_nil_iff] at this
  exact some this


/-! ## The questions noted answered only grow -/

/-- A call that is not about the questions leaves the questions noted answered as they were. -/
theorem give_answered (s : FlowDriverState) : s.give.1.answered = s.answered := by
  unfold FlowDriverState.give
  split
  · rfl
  · split
    · rfl
    · split
      · rfl
      · rw [(got_asks _ _).2.1]
        exact (takeNext_sameAsks s).answered

theorem ended_answered (s : FlowDriverState) (call : FlowCallPath) (how : TaskEnd) :
    (s.ended call how).1.answered = s.answered := by
  unfold FlowDriverState.ended
  split
  · rfl
  · split
    · rfl
    · exact (endCall_asks _ _ _).2.2.1

theorem closeEach_answered :
    ∀ (paths : List FlowCallPath) (s : FlowDriverState),
      (paths.foldl (fun s path => s.endCall path .closed) s).answered = s.answered := by
  intro paths
  induction paths with
  | nil => intro s; rfl
  | cons path rest ih => intro s; rw [List.foldl_cons, ih, (endCall_asks _ _ _).2.2.1]

theorem endStuck_answered (s : FlowDriverState) (ready : Bool) : (s.endStuck ready).answered = s.answered := by
  unfold FlowDriverState.endStuck
  split
  · rfl
  · exact closeEach_answered _ _

theorem closeStuck_answered (s : FlowDriverState) (ready : Bool) : (s.closeStuck ready).1.answered = s.answered := by
  unfold FlowDriverState.closeStuck
  split <;> rfl

theorem followUp_answered (replay : List (Key × Nat)) (s : FlowDriverState) (result : FlowResult) :
    (followUp replay s result).answered = s.answered := by
  unfold FlowDriverState.followUp
  split <;> rfl

/-- The poll of a question keeps every question noted answered, and notes the question it gives
when nothing reads it. -/
theorem asked_answered (s : FlowDriverState) (key : Key) :
    (∀ q ∈ s.answered, q ∈ (s.asked key).1.answered)
      ∧ ((s.asked key).2 = true → (key, s.asksGivenOf key) ∈ (s.asked key).1.answered) := by
  constructor
  · intro q mem
    show q ∈ (if s.isDone key || s.readsAsks key then s.answered else s.answered ++ [(key, s.asksGivenOf key)])
    split
    · exact mem
    · exact List.mem_append_left _ mem
  · intro unread
    have quiet : (s.isDone key || s.readsAsks key) = false := by
      simp only [FlowDriverState.asked, Bool.and_eq_true, Bool.not_eq_true'] at unread
      simp [unread.1, unread.2]
    show (key, s.asksGivenOf key) ∈ (if s.isDone key || s.readsAsks key then s.answered else s.answered ++ [(key, s.asksGivenOf key)])
    rw [quiet]
    exact List.mem_append_right _ List.mem_cons_self

/-- An answer of flow code keeps every question noted answered, and notes the question when it is
taken. -/
theorem answer_answered (s : FlowDriverState) (key : Key) (number : Nat) :
    (∀ q ∈ s.answered, q ∈ (s.answer key number).1.answered)
      ∧ ((s.answer key number).2 = true → (key, number) ∈ (s.answer key number).1.answered) := by
  constructor
  · intro q mem
    show q ∈ (if decide (number < s.asksGivenOf key) && !s.answered.contains (key, number) then
      s.answered ++ [(key, number)] else s.answered)
    split
    · exact List.mem_append_left _ mem
    · exact mem
  · intro taken
    show (key, number) ∈ (if decide (number < s.asksGivenOf key) && !s.answered.contains (key, number) then
      s.answered ++ [(key, number)] else s.answered)
    simp only [show (decide (number < s.asksGivenOf key) && !s.answered.contains (key, number)) = true from taken,
      ↓reduceIte]
    exact List.mem_append_right _ List.mem_cons_self

/-- The close of the questions notes answered every question it closes. -/
theorem closeQuestions_answered (s : FlowDriverState) (ready : Bool) :
    (s.closeQuestions ready).1.answered = s.answered ++ (s.closeQuestions ready).2 := rfl

/-- The run takes back the mark of a question whose answer it could not write: every other
question noted answered stays noted, and that one is no longer noted answered, so it is among the
unanswered questions of its key again. -/
theorem answerLost_answered {s : FlowDriverState} (h : AsksAgree s) (key : Key) (number : Nat) :
    (∀ q ∈ s.answered, q ≠ (key, number) → q ∈ (s.answerLost key number).answered)
      ∧ (key, number) ∉ (s.answerLost key number).answered := by
  refine ⟨fun q mem ne => (List.mem_erase_of_ne ne).mpr mem, h.once.not_mem_erase⟩

/-- A question flow code's answer is taken for was not noted answered. -/
theorem answer_unnoted (s : FlowDriverState) (key : Key) (number : Nat) (taken : (s.answer key number).2 = true) :
    (key, number) ∉ s.answered := by
  intro mem
  have noted : s.answered.contains (key, number) = true := List.elem_iff.mpr mem
  have both : (decide (number < s.asksGivenOf key) && !s.answered.contains (key, number)) = true := taken
  rw [noted] at both
  simp at both

end FlowDriverState

/-- info: 'Contraagent.FlowDriverState.Reachable.asksAgree' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms FlowDriverState.Reachable.asksAgree

end Contraagent
