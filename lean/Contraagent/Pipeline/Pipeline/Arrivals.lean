import Contraagent.Pipeline.Pipeline.Reuse
import Contraagent.Pipeline.Pipeline.Known
import Contraagent.Dispatch.Flow.Places
import Contraagent.Dispatch.Flow.Reads

/-!
# The arrivals log records what each `Arrivals` gave

The run keeps the order in which each `Arrivals` gave its items in the arrivals log
(`arrivals.jsonl`, `Runs/Arrivals.lean`). After every call of the driver, the run appends the row
of each item the driver took to record, every byte of it, before the item reaches the flow code
(`withDriver`); when the append fails while the run goes on (a full disk), it loses the row, and
writes no later row of that `Arrivals` in the invocation (`arrivalsLost`). A resume ends the log's
line with no end, reads its rows once as the invocation begins (`records`), and gives each new
`Arrivals` the record those rows hold for its flow call and number (`recordFor`).

`Reachable.arrivalsKept`: in every state an invocation reaches, the log's last line is ended, its
rows are those it held as the invocation began and then the rows the driver recorded that the run
wrote, in order (`writtenUnder`: those of an `Arrivals` before the place of the row the run lost of
it), each row the run lost is one the driver recorded, it lost one row of an `Arrivals` at most, and
each `Arrivals` of the invocation was given the record of its flow call and number.

`Reachable.record_taken`: of each `Arrivals` of the invocation, its record is what the arrivals log
held for its flow call and number as the invocation began, as the resume read it; and while the run
lost no row of it, what a reader reads of the log for that flow call and number now is what the
`Arrivals` gave, once it gave an item while it did not follow its record, and else the record it was
given, whose first items are those it gave. An `Arrivals` that diverged from its record writes its
rows from the place it diverged, so the reader keeps the record's items before it.
`Reachable.record_lost`: once the run lost a row of it, at the place `q`, the `Arrivals` gave the
item there all the same, and what a reader reads begins with the items it gave before `q` and holds
nothing past them; only when no row of it reached the log in the invocation is it the record the
`Arrivals` was given. `Reachable.resume_records`: a row the run was appending as the invocation ended
is read by the next resume when every byte of it reached the disk; else it is a line the reader
cannot read, and the resume reads the rows before it, as of a row the run lost. A reader skips each
later row of an `Arrivals` whose record ended at a place (`recordAfter_skips`), and an `Arrivals`
that gave as many items as its record holds is past its end, and chooses in the order its items
arrive (`FlowDriverState.nextArrival_past`): the next resume follows the record up to that place and
chooses anew from there.

`Reachable.started_logged`: the queue's log tells of each key the driver holds as started as
started, for the run tells the driver of a key only at its `start`. `Reachable.arrivals_woken`: an
`Arrivals` that waits is not one whose next read would not wait (`FlowDriverState.goesOn`).

`Invocations.arrivals_take_record`: across invocations, an `Arrivals` takes the record of the earlier
invocation in its order, while the record's items can be had from it. Take an `Arrivals` of an
invocation that follows its record, where the record names a result or a row at its place. When the item is
the next of one of its sources, which is flow code's determinism (it adds the same sources in the
same order as in the invocation that recorded the item, and stays outside the proofs), and the
resume skipped the item's task: the `Arrivals` gives that item, or waits for it until it is given,
and still follows its record; or, when the item is a row past those the skipped result counts, or the
run marks another attempt than the record does, it stops following its record there and goes on in
the order its items arrive, which is sound. `Invocations.skipped_reuses` gives the rest: the task did
not start in the invocation, its result is the skipped one, and once it is given, so are all the
rows it counts. The mark of a result is the id of the journal row of its attempt, and of a row the
life of the rows. `Reachable.arrivals_marked`: each row the run writes names the attempt of the item
the read gave the flow code then (`attempted`, the id of the row the run made of the key's last
attempt). `Invocations.arrivals_same_attempt`: an item the `Arrivals` gives from its record is of the
attempt the record marks, the one the resume skipped the task on. `Invocations.arrivals_read_before`
joins the two: while a resume follows the record, the flow code reads what it read before. These three
are restated for a result or a row (`item.notice = none`); an outcome has its own theorems.

The outcome of a notice flow code sent a task is a source of an `Arrivals` too. Its item names the
notice by its task's key and its place among the notices flow code sent the task in the invocation
(`outcomeItem`, `noticePlace`), which flow code that runs again gives again; its mark is the notice's
ticket (`ArrivalMark.notice`, `noticeMark`): its number in the task's notices log, or the refusal it got
as it was sent, which is its outcome. A notice the run holds has no ticket yet, and the run knows no
outcome of it (`knownOutcome`), so it gives none. `Reachable.outcomes_given`:
the run gives the flow code the outcome of each notice whose outcome it knows, in the step that lets it
know it, the read of the notices log (`readNotices`, `FlowDriver._decided`); so the outcome arrives in
the order of the items given as the run knows it, and its row reaches the arrivals log before flow code
reads it, as any other item's (`Reachable.arrivalsKept`). `Reachable.arrivals_take_outcome`: an
`Arrivals` that follows its record at an outcome gives it from its record once the run gave it and
the notice has the ticket the record marks; waits while the run did not give it; and else chooses anew
in the order its items arrive. `Reachable.outcome_read_before`: an outcome given from the record is of
a notice with the ticket that the notice of the earlier invocation had as its row was written. A log
keeps its rows across invocations and numbers its notices by their place, so a number names the same
notice: of a task the resume skipped, a notice with an id that flow code sends again takes effect in
the life of the task's record and gets that notice's ticket (`Notices.notify`), its number or its
refusal; a notice with no id is a new notice each time, with a new number or a refusal, and a notice
to a task that runs again is sent in a new life. The outcome the log decides of one notice is final
(`Notices.Reachable.outcome_final`), and a refusal is the outcome, so the flow code reads what it read
before. `Reachable.arrivals_take_refused`: the run knows the outcome of a refused notice once the
notice got its refusal, so it gave it, and an `Arrivals` that follows its record takes it from the
record at once when the notice got the refusal the record marks. `Reachable.refusal_read_before`: the
flow code then reads that refusal, as it did in the invocation that recorded it. At the outcome of a
notice refused otherwise than the record marks, the `Arrivals` chooses anew: a notice with no id that
the record marks refused `full` or `long`, for one, is refused `ended` when flow code sends it again to
a task the resume skipped.

`Reachable.closeStuck_arrivals`: when the driver closes the flow calls that nothing will answer, no
`Arrivals` waits, those that wait for an outcome too: each outcome source names a notice flow code
sent in the invocation (`Reachable.outcomesSourced`), an outcome the run did not give is one it does
not know (`Reachable.ungiven_unknown`), and the task of such a notice is open (`Reachable.unknown_open`),
which the driver's `stuck_arrivals` needs of it. The ids `uuid4` made in the invocation do not collide,
as the run's other theorems of the end of a task assume.
-/

namespace Contraagent

namespace PipelineState

/-! ## What leaves the arrivals log as it was -/

/-- `t` holds the arrivals log of `s`, the rows it read as the invocation began, the rows the
driver recorded, its `Arrivals` but whether each is open and waits (`Arrivals.core`), the `Arrivals`
a row of which the run could not write, the keys the driver holds as started, and each key's place
in the journal as the invocation began. -/
structure ArrivalsFrame (s t : PipelineState) : Prop where
  arrivals : t.arrivals = s.arrivals
  records : t.records = s.records
  rows : t.driver.arrivalRows = s.driver.arrivalRows
  made : t.driver.arrivalsMade.map (·.core) = s.driver.arrivalsMade.map (·.core)
  lost : t.arrivalsLost = s.arrivalsLost
  startedKeys : t.driver.startedKeys = s.driver.startedKeys
  replay : t.replay = s.replay
  deadlines : t.deadlines = s.deadlines

theorem ArrivalsFrame.refl (s : PipelineState) : ArrivalsFrame s s := ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩

theorem ArrivalsFrame.trans {s t u : PipelineState} (first : ArrivalsFrame s t) (second : ArrivalsFrame t u) :
    ArrivalsFrame s u :=
  ⟨second.arrivals.trans first.arrivals, second.records.trans first.records, second.rows.trans first.rows,
    second.made.trans first.made, second.lost.trans first.lost, second.startedKeys.trans first.startedKeys,
    second.replay.trans first.replay, second.deadlines.trans first.deadlines⟩

/-- The run's read of a notices log gives the flow code the outcomes it knows, and wakes the
`Arrivals` that wait for one, but keeps the frame of the arrivals log. -/
theorem readNotices_arrivals (s : PipelineState) (cfg : PipelineConfig) (key : Key) :
    ArrivalsFrame s (s.readNotices cfg key) := by
  refine ⟨rfl, rfl, rfl, ?_, rfl, rfl, rfl, rfl⟩
  obtain ⟨g, keeps, woken⟩ := FlowDriverState.decided_woken s.driver
    ((PipelineState.readNotices s cfg key).driver.outcomeWaiters.map (·.1)) []
  show (s.driver.decided _ _).arrivalsMade.map (·.core) = _
  obtain ⟨g', keeps', woken'⟩ := FlowDriverState.decided_woken s.driver
    ({ s with noticesRead := (key, (s.noticesOf cfg key).length) :: s.noticesRead.filter (·.1 != key) }.knownHandles cfg)
    ({ s with noticesRead := (key, (s.noticesOf cfg key).length) :: s.noticesRead.filter (·.1 != key) }.knownOutcomes cfg)
  rw [woken', List.map_map]
  exact List.map_congr_left fun a _ => (keeps' a).1

theorem ArrivalsFrame.readNotices {s u : PipelineState} (frame : ArrivalsFrame s u) (cfg : PipelineConfig) (key : Key) :
    ArrivalsFrame s (u.readNotices cfg key) :=
  frame.trans (readNotices_arrivals u cfg key)

/-- The run's place of the notices it holds for a key keeps the frame of the arrivals log. -/
theorem ArrivalsFrame.place {s u : PipelineState} (frame : ArrivalsFrame s u) (cfg : PipelineConfig) (key : Key)
    (fails : Bool) : ArrivalsFrame s (u.place cfg key fails) := by
  unfold PipelineState.place
  refine ArrivalsFrame.readNotices (frame.trans ?_) cfg key
  exact ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩

theorem followUp_arrivals (replay : List (Key × Nat)) (d : FlowDriverState) (result : FlowResult) :
    (FlowDriverState.followUp replay d result).arrivalRows = d.arrivalRows
      ∧ (FlowDriverState.followUp replay d result).arrivalsMade.map (·.core) = d.arrivalsMade.map (·.core) :=
  ⟨(FlowDriverState.followUp_keeps replay d result).records, (FlowDriverState.followUp_keeps replay d result).cores⟩

theorem handle_arrivals (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (event : QueueEvent) :
    ArrivalsFrame s (handle cfg env s event) := by
  cases event with
  | start task attempt running slots =>
    simp only [handle]
    split <;> (try split) <;> (refine ArrivalsFrame.place ?_ _ _ _; exact ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩)
  | ended result attempt => refine ArrivalsFrame.place ?_ _ _ _; exact ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
  | deferred task cause => refine ArrivalsFrame.place ?_ _ _ _; exact ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
  | finished result =>
    exact ⟨rfl, rfl, (followUp_arrivals _ _ _).1, (followUp_arrivals _ _ _).2, rfl,
      FlowDriverState.followUp_startedKeys _ _ _, rfl, rfl⟩
  | asked task number => rw [handle_asked]; exact ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
  | _ => exact ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩

theorem withQueue_arrivals (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (q : QueueState) :
    ArrivalsFrame s (s.withQueue cfg env q) := by
  have each : ∀ (events : List QueueEvent) (s : PipelineState), ArrivalsFrame s (events.foldl (handle cfg env) s) := by
    intro events
    induction events with
    | nil => intro s; exact ArrivalsFrame.refl s
    | cons event rest ih => intro s; exact (handle_arrivals cfg env s event).trans (ih _)
  exact ArrivalsFrame.trans (t := { s with queue := q }) ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩ (each _ _)

/-- A step about the questions keeps the frame of the arrivals log: it wakes `Arrivals` at most. -/
theorem AsksStep.arrivals {s t : PipelineState} (step : AsksStep s t) : ArrivalsFrame s t := by
  refine ⟨by rw [step.shape], by rw [step.shape], step.keeps.records, step.keeps.cores, by rw [step.shape], ?_,
    by rw [step.shape], by rw [step.shape]⟩
  rw [step.shape]

theorem tellCancel_arrivals (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) :
    ArrivalsFrame s (s.tellCancel cfg env key) := by
  unfold tellCancel
  dsimp only
  split
  · refine ArrivalsFrame.readNotices ?_ cfg key
    exact (withQueue_arrivals cfg env s _).trans ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
  · exact withQueue_arrivals cfg env s _

theorem cancelTask_arrivals (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) (reason : String) :
    ArrivalsFrame s (s.cancelTask cfg env key reason).1 :=
  cancelTask_induct (ArrivalsFrame s ·) (ArrivalsFrame.refl s) fun c =>
    ArrivalsFrame.trans (t := { s with cancels := c }) ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩ (tellCancel_arrivals cfg env _ key)

theorem cancelEach_arrivals (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), ArrivalsFrame s (keys.foldl (cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s; exact ArrivalsFrame.refl s
  | cons key rest ih => intro s; exact (cancelTask_arrivals cfg env s key unawaitedReason).trans (ih _)

/-- A call of the driver, past the rows it records: what the run gives the queue of it leaves the
arrivals log as it was. -/
theorem drive_arrivals (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (driver : FlowDriverState)
    (made : List Task) : ArrivalsFrame (s.withDriver cfg env driver) (s.drive cfg env driver made) := by
  unfold drive
  dsimp only
  exact (withQueue_arrivals cfg env _ _).trans (cancelEach_arrivals cfg env _ _)

/-! ## The arrivals log of an invocation -/

/-- Whether the run wrote the row `row` that the driver recorded, given the rows it lost
(`arrivalsLost`): it lost no row of the row's `Arrivals` at the row's place or before. -/
def writtenUnder (lost : List (String × Nat × Nat)) (row : ArrivalRow) : Bool :=
  !lost.any fun entry => entry.1 == row.call && entry.2.1 == row.arrivals && decide (entry.2.2 ≤ row.place)

theorem writtenUnder_append (lost more : List (String × Nat × Nat)) (row : ArrivalRow) :
    writtenUnder (lost ++ more) row = (writtenUnder lost row && writtenUnder more row) := by
  simp [writtenUnder, List.any_append, Bool.not_or]

/-- What the run keeps of the arrivals log in an invocation: its last line is ended; its rows are
those it held as the invocation began, then the rows the driver recorded that the run wrote, in
order (`writtenUnder`); each `Arrivals` was given the record that those first rows hold for its
flow call and number, with its marks; each row the run lost is one the driver recorded; it lost
one row of an `Arrivals` at most; and the last line of the deadlines' rows is ended. -/
structure ArrivalsKept (cfg : PipelineConfig) (s : PipelineState) : Prop where
  ended : s.arrivals.tail = []
  rows : s.arrivals.rows cfg.arrivalsFormat
    = s.records ++ s.driver.arrivalRows.reverse.filter (writtenUnder s.arrivalsLost)
  oracles : ∀ a ∈ s.driver.arrivalsMade, a.oracle = recordOf s.records a.call.id a.number
  marks : ∀ a ∈ s.driver.arrivalsMade, a.marks = marksOf s.records a.call.id a.number
  lostRows : ∀ entry ∈ s.arrivalsLost, ∃ row ∈ s.driver.arrivalRows,
    row.call = entry.1 ∧ row.arrivals = entry.2.1 ∧ row.place = entry.2.2
  lostOnce : (s.arrivalsLost.map fun entry => (entry.1, entry.2.1)).Nodup
  deadlinesEnded : s.deadlines.tail = []

theorem ArrivalsKept.frame {cfg : PipelineConfig} {s t : PipelineState} (h : ArrivalsKept cfg s)
    (frame : ArrivalsFrame s t) : ArrivalsKept cfg t := by
  refine ⟨by rw [frame.arrivals]; exact h.ended,
    by rw [frame.arrivals, frame.records, frame.rows, frame.lost]; exact h.rows, fun a mem => ?_, fun a mem => ?_,
    fun entry mem => ?_, by rw [frame.lost]; exact h.lostOnce, by rw [frame.deadlines]; exact h.deadlinesEnded⟩
  · rw [frame.records]
    obtain ⟨b, held, same⟩ := FlowDriverState.core_mem frame.made mem
    obtain ⟨_, call, number, _, _, oracle, _⟩ := FlowDriverState.core_eq same
    rw [← oracle, ← call, ← number]
    exact h.oracles b held
  · rw [frame.records]
    obtain ⟨b, held, same⟩ := FlowDriverState.core_mem frame.made mem
    obtain ⟨_, call, number, _, _, _, _, marked⟩ := FlowDriverState.core_eq same
    rw [← marked, ← call, ← number]
    exact h.marks b held
  · rw [frame.rows]
    exact h.lostRows entry (frame.lost ▸ mem)

theorem newerRows_suffix {before after : List ArrivalRow} (grows : before <:+ after) :
    before.reverse ++ newerRows before after = after.reverse := by
  obtain ⟨front, rfl⟩ := grows
  unfold newerRows
  rw [List.length_append, Nat.add_sub_cancel, List.take_left, List.reverse_append]

theorem newerRows_same (rows : List ArrivalRow) : newerRows rows rows = [] := by
  simp [newerRows]

theorem newerRows_cons (row : ArrivalRow) (rows : List ArrivalRow) : newerRows rows (row :: rows) = [row] := by
  simp [newerRows]

/-- A call of the driver that records nothing, or one row past each row it recorded before of the
same `Arrivals`, and gives each new `Arrivals` the record of its flow call and number, keeps the
arrivals log as `ArrivalsKept` says: the run appends the new row, every byte of it, unless it lost
a row of its `Arrivals` before; or, when the append fails, it loses the row, and writes no later row
of its `Arrivals`. -/
theorem ArrivalsKept.withDriver {cfg : PipelineConfig} {s : PipelineState} (h : ArrivalsKept cfg s) (env : PipelineEnv)
    {driver : FlowDriverState}
    (recorded : FlowDriverState.Recorded (fun call number => recordOf s.records call.id number)
      (fun call number => marksOf s.records call.id number) s.driver driver)
    (step : FlowDriverState.RowsStep s.driver driver) : ArrivalsKept cfg (s.withDriver cfg env driver) := by
  have deadlinesEnded : (s.withDriver cfg env driver).deadlines.tail = [] :=
    Log.changeRows_ended cfg.deadlineFormat s.deadlines h.deadlinesEnded _
  have oracles : ∀ a ∈ driver.arrivalsMade, a.oracle = recordOf s.records a.call.id a.number := by
    intro a mem
    rcases recorded.2 a mem with ⟨b, held, call, number, oracle, _⟩ | given
    · rw [← oracle, ← call, ← number]
      exact h.oracles b held
    · exact given.1
  have marks : ∀ a ∈ driver.arrivalsMade, a.marks = marksOf s.records a.call.id a.number := by
    intro a mem
    rcases recorded.2 a mem with ⟨b, held, call, number, _, marked⟩ | given
    · rw [← marked, ← call, ← number]
      exact h.marks b held
    · exact given.2
  have appended : ∀ added : List ArrivalRow,
      (s.arrivals.changeRows cfg.arrivalsFormat fun rows => rows ++ added).rows cfg.arrivalsFormat
        = s.arrivals.rows cfg.arrivalsFormat ++ added := fun added =>
    Log.changeRows_rows cfg.arrivalsFormat s.arrivals h.ended _ (List.prefix_append _ _)
  have endedAfter : ∀ added : List ArrivalRow,
      (s.arrivals.changeRows cfg.arrivalsFormat fun rows => rows ++ added).tail = [] := fun added =>
    Log.changeRows_ended _ _ h.ended _
  rcases step with same | ⟨row, grown, newest⟩
  · /- No new row: nothing is appended, and nothing is lost. -/
    have fresh : s.freshRows driver = [] := by
      unfold freshRows
      rw [same, newerRows_same]
      rfl
    have lostSame : (s.withDriver cfg env driver).arrivalsLost = s.arrivalsLost := by
      show (if env.arrivalsFail then s.arrivalsLost ++ (s.freshRows driver).map _ else s.arrivalsLost) = _
      rw [fresh]
      split <;> simp
    have logSame : (s.withDriver cfg env driver).arrivals.rows cfg.arrivalsFormat = s.arrivals.rows cfg.arrivalsFormat
        ∧ (s.withDriver cfg env driver).arrivals.tail = [] := by
      show ((if env.arrivalsFail then s.arrivals
        else s.arrivals.changeRows cfg.arrivalsFormat fun rows => rows ++ s.freshRows driver).rows cfg.arrivalsFormat) = _
        ∧ (if env.arrivalsFail then s.arrivals
          else s.arrivals.changeRows cfg.arrivalsFormat fun rows => rows ++ s.freshRows driver).tail = []
      split
      · exact ⟨rfl, h.ended⟩
      · rw [appended, fresh, List.append_nil]
        exact ⟨rfl, endedAfter _⟩
    refine ⟨logSame.2, ?_, oracles, marks, fun entry mem => ?_, ?_, deadlinesEnded⟩
    · rw [logSame.1, lostSame, h.rows]
      show _ = s.records ++ driver.arrivalRows.reverse.filter _
      rw [same]
    · rw [lostSame] at mem
      show ∃ r ∈ driver.arrivalRows, _
      rw [same]
      exact h.lostRows entry mem
    · rw [lostSame]; exact h.lostOnce
  · /- One new row, past each row recorded before of its `Arrivals`. -/
    have oldRows : ∀ entry ∈ s.arrivalsLost, entry.1 = row.call → entry.2.1 = row.arrivals → entry.2.2 < row.place := by
      intro entry mem call number
      obtain ⟨old, held, oldCall, oldNumber, oldPlace⟩ := h.lostRows entry mem
      rw [← oldPlace]
      exact newest old held (oldCall.trans call) (oldNumber.trans number)
    have rowsIs : driver.arrivalRows.reverse = s.driver.arrivalRows.reverse ++ [row] := by
      rw [grown, List.reverse_cons]
    have lostRowsAfter : ∀ entry ∈ s.arrivalsLost, ∃ r ∈ driver.arrivalRows,
        r.call = entry.1 ∧ r.arrivals = entry.2.1 ∧ r.place = entry.2.2 := by
      intro entry mem
      obtain ⟨r, held, rest⟩ := h.lostRows entry mem
      exact ⟨r, by rw [grown]; exact List.mem_cons_of_mem _ held, rest⟩
    by_cases before : (s.arrivalsLost.any fun entry => entry.1 == row.call && entry.2.1 == row.arrivals) = true
    · /- A row of its `Arrivals` was lost: the run writes none of it. -/
      have fresh : s.freshRows driver = [] := by
        unfold freshRows
        rw [grown, newerRows_cons]
        simp [before]
      have unwritten : writtenUnder s.arrivalsLost row = false := by
        obtain ⟨entry, mem, its⟩ := List.any_eq_true.mp before
        simp only [Bool.and_eq_true, beq_iff_eq] at its
        have below := oldRows entry mem its.1 its.2
        unfold writtenUnder
        rw [Bool.not_eq_false']
        exact List.any_eq_true.mpr ⟨entry, mem, by simp [its.1, its.2]; omega⟩
      have lostSame : (s.withDriver cfg env driver).arrivalsLost = s.arrivalsLost := by
        show (if env.arrivalsFail then s.arrivalsLost ++ (s.freshRows driver).map _ else s.arrivalsLost) = _
        rw [fresh]
        split <;> simp
      have logSame : (s.withDriver cfg env driver).arrivals.rows cfg.arrivalsFormat = s.arrivals.rows cfg.arrivalsFormat
          ∧ (s.withDriver cfg env driver).arrivals.tail = [] := by
        show ((if env.arrivalsFail then s.arrivals
          else s.arrivals.changeRows cfg.arrivalsFormat fun rows => rows ++ s.freshRows driver).rows cfg.arrivalsFormat) = _
          ∧ (if env.arrivalsFail then s.arrivals
            else s.arrivals.changeRows cfg.arrivalsFormat fun rows => rows ++ s.freshRows driver).tail = []
        split
        · exact ⟨rfl, h.ended⟩
        · rw [appended, fresh, List.append_nil]
          exact ⟨rfl, endedAfter _⟩
      refine ⟨logSame.2, ?_, oracles, marks, fun entry mem => ?_, ?_, deadlinesEnded⟩
      · rw [logSame.1, lostSame, h.rows]
        show _ = s.records ++ driver.arrivalRows.reverse.filter _
        rw [rowsIs, List.filter_append]
        simp [unwritten]
      · rw [lostSame] at mem
        exact lostRowsAfter entry mem
      · rw [lostSame]; exact h.lostOnce
    · have fresh : s.freshRows driver = [row] := by
        unfold freshRows
        rw [grown, newerRows_cons]
        simp [before]
      have none : ∀ entry ∈ s.arrivalsLost, ¬(entry.1 = row.call ∧ entry.2.1 = row.arrivals) := by
        intro entry mem its
        exact before (List.any_eq_true.mpr ⟨entry, mem, by simp [its.1, its.2]⟩)
      have written : writtenUnder s.arrivalsLost row = true := by
        unfold writtenUnder
        rw [Bool.not_eq_true']
        refine List.any_eq_false.mpr fun entry mem its => none entry mem ?_
        simp only [Bool.and_eq_true, beq_iff_eq] at its
        exact ⟨its.1.1, its.1.2⟩
      cases fail : env.arrivalsFail
      · /- The append is whole. -/
        have logIs : (s.withDriver cfg env driver).arrivals
            = s.arrivals.changeRows cfg.arrivalsFormat fun rows => rows ++ s.freshRows driver := by
          show (if env.arrivalsFail then _ else _) = _
          rw [fail]; rfl
        have lostSame : (s.withDriver cfg env driver).arrivalsLost = s.arrivalsLost := by
          show (if env.arrivalsFail then _ else s.arrivalsLost) = _
          rw [fail]; rfl
        refine ⟨by rw [logIs]; exact endedAfter _, ?_, oracles, marks, fun entry mem => ?_, ?_, deadlinesEnded⟩
        · rw [logIs, appended, fresh, lostSame, h.rows]
          show _ = s.records ++ driver.arrivalRows.reverse.filter _
          rw [rowsIs, List.filter_append]
          simp [written]
        · rw [lostSame] at mem
          exact lostRowsAfter entry mem
        · rw [lostSame]; exact h.lostOnce
      · /- The append fails: the run loses the row, and writes no later row of its `Arrivals`. -/
        have logIs : (s.withDriver cfg env driver).arrivals = s.arrivals := by
          show (if env.arrivalsFail then _ else _) = _
          rw [fail]; rfl
        have lostIs : (s.withDriver cfg env driver).arrivalsLost = s.arrivalsLost ++ [(row.call, row.arrivals, row.place)] := by
          show (if env.arrivalsFail then s.arrivalsLost ++ (s.freshRows driver).map _ else _) = _
          rw [fail, fresh]
          rfl
        have oldSame : ∀ r ∈ s.driver.arrivalRows.reverse,
            writtenUnder (s.arrivalsLost ++ [(row.call, row.arrivals, row.place)]) r = writtenUnder s.arrivalsLost r := by
          intro r mem
          rw [writtenUnder_append]
          have later : writtenUnder [(row.call, row.arrivals, row.place)] r = true := by
            unfold writtenUnder
            simp only [List.any_cons, List.any_nil, Bool.or_false, Bool.not_eq_true', Bool.and_eq_false_iff,
              beq_eq_false_iff_ne, ne_eq, decide_eq_false_iff_not, Nat.not_le]
            by_cases call : row.call = r.call
            · by_cases number : row.arrivals = r.arrivals
              · exact Or.inr (newest r (List.mem_reverse.mp mem) call.symm number.symm)
              · exact Or.inl (Or.inr number)
            · exact Or.inl (Or.inl call)
          rw [later, Bool.and_true]
        refine ⟨by rw [logIs]; exact h.ended, ?_, oracles, marks, fun entry mem => ?_, ?_, deadlinesEnded⟩
        · rw [logIs, lostIs, h.rows]
          show _ = s.records ++ driver.arrivalRows.reverse.filter _
          rw [rowsIs, List.filter_append, List.filter_congr oldSame]
          have last : writtenUnder (s.arrivalsLost ++ [(row.call, row.arrivals, row.place)]) row = false := by
            rw [writtenUnder_append]
            simp [writtenUnder]
          simp [last]
        · rw [lostIs] at mem
          rcases List.mem_append.mp mem with old | new
          · exact lostRowsAfter entry old
          · simp only [List.mem_singleton] at new
            subst new
            exact ⟨row, by rw [grown]; exact List.mem_cons_self, rfl, rfl, rfl⟩
        · rw [lostIs, List.map_append]
          refine List.nodup_append.mpr ⟨h.lostOnce, by simp, fun x old y new => ?_⟩
          simp only [List.map_cons, List.map_nil, List.mem_singleton] at new
          subst new
          obtain ⟨entry, mem, rfl⟩ := List.mem_map.mp old
          intro same
          simp only [Prod.mk.injEq] at same
          exact none entry mem same

/-- A call of the driver keeps the arrivals log as `ArrivalsKept` says. -/
theorem ArrivalsKept.drive {cfg : PipelineConfig} {s : PipelineState} (h : ArrivalsKept cfg s) (env : PipelineEnv)
    {driver : FlowDriverState}
    (recorded : FlowDriverState.Recorded (fun call number => recordOf s.records call.id number)
      (fun call number => marksOf s.records call.id number) s.driver driver)
    (step : FlowDriverState.RowsStep s.driver driver) (made : List Task) : ArrivalsKept cfg (s.drive cfg env driver made) :=
  (h.withDriver env recorded step).frame (drive_arrivals cfg env s driver made)

/-- A call of the driver that the driver's description takes keeps the arrivals log as
`ArrivalsKept` says. -/
theorem ArrivalsKept.driveKeeps {cfg : PipelineConfig} {s : PipelineState} (h : ArrivalsKept cfg s) (env : PipelineEnv)
    {driver : FlowDriverState} (keeps : FlowDriverState.Keeps s.driver driver) (made : List Task) :
    ArrivalsKept cfg (s.drive cfg env driver made) :=
  h.drive env (keeps.recorded _ _) keeps.rowsStep made

theorem resume_arrivalsKept (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState)
    (appending : Option TaskResult) : ArrivalsKept cfg (s.resume cfg env appending) := by
  refine ⟨Log.endLine_tail _, ?_, (fun a mem => nomatch mem), (fun a mem => nomatch mem), (fun _ mem => nomatch mem),
    List.nodup_nil, Log.endLine_tail _⟩
  show (s.arrivalsRead cfg env).rows cfg.arrivalsFormat = (s.arrivalsRead cfg env).rows cfg.arrivalsFormat ++ []
  rw [List.append_nil]

/-- In every state an invocation reaches, the arrivals log is as `ArrivalsKept` says. -/
theorem Reachable.arrivalsKept {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) : ArrivalsKept cfg s := by
  induction h with
  | start => exact ⟨rfl, rfl, (fun _ mem => nomatch mem), (fun _ mem => nomatch mem), (fun _ mem => nomatch mem),
      List.nodup_nil, rfl⟩
  | @called _ _ s env call decl unit asked after node _ made _ ih =>
    rw [taskCall_called made]
    exact (ih.frame (t := { s with graph := (s.graphCall call decl unit asked after).1, made := env.task :: s.made })
      ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩).driveKeeps
      env (FlowDriverState.add_quiet s.driver call node.key env.task.cancellable).toKeeps [env.task]
  | @refused _ _ s env call decl unit asked after why _ refused ih =>
    rw [taskCall_refused refused]
    exact ih.frame ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
  | createTop env _ ih => exact ih.driveKeeps env (FlowDriverState.create_quiet _ _).toKeeps _
  | create env _ _ _ ih => exact ih.driveKeeps env (FlowDriverState.create_quiet _ _).toKeeps _
  | wait env _ _ _ _ ih => exact ih.driveKeeps env (FlowDriverState.wait_quiet _ _ _).toKeeps _
  | waited env _ _ _ _ ih => exact ih.driveKeeps env (FlowDriverState.waited_quiet _ _ _ _).toKeeps _
  | give env _ ih => exact ih.driveKeeps env (FlowDriverState.give_keeps _) _
  | cancelled env _ _ ih => exact ih.driveKeeps env (FlowDriverState.cancelled_quiet _ _).toKeeps _
  | ended env _ _ _ ih => exact ih.driveKeeps env (FlowDriverState.ended_quiet _ _ _).toKeeps _
  | closeStuck env _ _ ih => exact ih.driveKeeps env (FlowDriverState.stuck_quiet _ _).toKeeps _
  | endStuck env _ _ ih => exact ih.driveKeeps env (FlowDriverState.endStuck_quiet _ _).toKeeps _
  | cancelRest env _ ih => exact ih.driveKeeps env (FlowDriverState.cancelRest_quiet _).toKeeps _
  | closeRest env _ ih => exact ih.driveKeeps env (FlowDriverState.closeRest_quiet _).toKeeps _
  | iterate env _ _ _ _ ih => exact ih.driveKeeps env (FlowDriverState.iterate_quiet _ _ _).toKeeps _
  | nextRow env _ _ _ ih => exact ih.driveKeeps env (FlowDriverState.nextRow_quiet _ _ _).toKeeps _
  | closeRows env _ _ ih => exact ih.driveKeeps env (FlowDriverState.closeRows_quiet _ _).toKeeps _
  | arrivals env call sources _ _ ih =>
    exact ih.drive env (FlowDriverState.arrivals_recorded _ call sources _ _)
      (Or.inl (FlowDriverState.arrivals_arrivalRows _ _ _ _ _)) _
  | addSource env id source _ _ ih =>
    exact ih.drive env (FlowDriverState.addSource_recorded _ id source _ _)
      (Or.inl (FlowDriverState.addSource_arrivalRows _ _ _)) _
  | nextArrival env call id reached ih =>
    exact ih.drive env (FlowDriverState.nextArrival_recorded _ _ call id _ _)
      (reached.components.driver.nextArrival_rowsStep _ call id) _
  | closeArrivals env _ _ ih => exact ih.driveKeeps env (FlowDriverState.closeArrivals_quiet _ _).toKeeps _
  | started env _ _ _ ih => exact ih.driveKeeps env (FlowDriverState.started_quiet _ _).toKeeps _
  | pass env _ ih => exact ih.frame (withQueue_arrivals cfg env _ _)
  | done env _ _ _ _ _ _ _ _ _ _ ih => exact ih.frame (withQueue_arrivals cfg env _ _)
  | giveUp env _ ih => exact ih.frame (withQueue_arrivals cfg env _ _)
  | take _ _ _ _ _ _ ih => exact ih.frame ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
  | ask _ _ _ _ _ ih => exact ih.frame ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
  | emit _ _ _ _ _ _ ih => exact ih.frame ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
  | @poll _ _ s key _ _ _ ih =>
    refine ih.frame ?_
    unfold PipelineState.poll
    split
    · exact ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
    · split
      · refine ⟨rfl, rfl, ?_, ?_, rfl, FlowDriverState.emitted_startedKeys _ _, rfl, rfl⟩ <;>
          (unfold FlowDriverState.emitted; split <;> rfl)
      · exact ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
  | reserve _ _ _ _ ih => exact ih.frame ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
  | stop _ ih => exact ih.frame ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
  | settle _ _ _ _ ih => exact ih.frame ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
  | personNotice _ _ _ ih => exact ih.frame ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
  | notify key id text _ ih =>
    exact ih.frame (by
      rcases notify_cases cfg _ key id text with is | is <;> rw [is] <;>
        (refine ArrivalsFrame.readNotices ?_ cfg key; exact ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩))
  | question _ _ _ _ _ _ _ ih => exact ih.frame ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
  | @pollAsk _ _ s key written _ _ _ ih =>
    exact ih.frame (pollAsk_step cfg s key written).arrivals
  | handAnswer _ _ _ _ _ _ _ ih => exact ih.frame ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
  | @answer _ _ s key number text _ ih =>
    exact ih.frame (answer_step cfg s key number text).arrivals
  | @closeAsked _ _ s env ready now lost _ ih =>
    exact ih.frame (closeAsked_step cfg s env ready now lost).arrivals
  | iterateAsks env _ _ _ _ ih =>
    exact ih.driveKeeps env (FlowDriverState.AsksOnly.quiet (FlowDriverState.iterateAsks_only _ _ _)).toKeeps _
  | nextAsk env _ _ _ ih =>
    exact ih.driveKeeps env (FlowDriverState.AsksOnly.quiet (FlowDriverState.nextAsk_only _ _ _)).toKeeps _
  | closeAsks env _ _ ih =>
    exact ih.driveKeeps env (FlowDriverState.AsksOnly.quiet (FlowDriverState.closeAsks_only _ _)).toKeeps _
  | awaitOutcome env _ _ _ _ _ _ ih =>
    exact ih.driveKeeps env (FlowDriverState.OutcomesOnly.quiet (FlowDriverState.awaitOutcome_only _ _ _ _ _)).toKeeps _
  | readNotices key _ ih => exact ih.frame (readNotices_arrivals _ cfg key)
  | cancelTask env key reason _ _ ih => exact ih.frame (cancelTask_arrivals cfg env _ key reason)
  | resume env appending _ _ _ _ => exact resume_arrivalsKept cfg env _ appending
  | @deadline _ _ s env call seconds _ ih =>
    rcases deadline_cases cfg env s call seconds with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact ih.driveKeeps env (FlowDriverState.deadline_quiet _ _ _ _).toKeeps _
  | clock env _ ih => exact ih.driveKeeps env (FlowDriverState.due_keeps _ _ _) _
  | attach env _ ih => exact ih.driveKeeps env (FlowDriverState.attach_quiet _).toKeeps _
  | dueRecorded env _ ih => exact ih.driveKeeps env (FlowDriverState.due_keeps _ _ _) _

/-- What a driver step takes the run to keeps the frame of the run: the driver's own call
changes it, the rest of the step does not. -/
theorem Reachable.arrivals_began {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) : s.records = began.records ∧ s.replay = began.replay := by
  induction h with
  | start => exact ⟨rfl, rfl⟩
  | @called _ _ s env call decl unit asked after node _ made _ ih =>
    rw [taskCall_called made]
    exact ⟨(drive_arrivals cfg env _ _ _).records.trans ih.1, (drive_arrivals cfg env _ _ _).replay.trans ih.2⟩
  | @refused _ _ s env call decl unit asked after why _ refused ih =>
    rw [taskCall_refused refused]; exact ih
  | pass env _ ih => exact ⟨(withQueue_arrivals cfg env _ _).records.trans ih.1, (withQueue_arrivals cfg env _ _).replay.trans ih.2⟩
  | done env _ _ _ _ _ _ _ _ _ _ ih =>
    exact ⟨(withQueue_arrivals cfg env _ _).records.trans ih.1, (withQueue_arrivals cfg env _ _).replay.trans ih.2⟩
  | giveUp env _ ih =>
    exact ⟨(withQueue_arrivals cfg env _ _).records.trans ih.1, (withQueue_arrivals cfg env _ _).replay.trans ih.2⟩
  | @poll _ _ s key _ _ _ ih =>
    unfold PipelineState.poll
    split
    · exact ih
    · split <;> exact ih
  | resume _ _ _ _ _ _ => exact ⟨rfl, rfl⟩
  | take _ _ _ _ _ _ ih => exact ih
  | ask _ _ _ _ _ ih => exact ih
  | emit _ _ _ _ _ _ ih => exact ih
  | reserve _ _ _ _ ih => exact ih
  | stop _ ih => exact ih
  | settle _ _ _ _ ih => exact ih
  | personNotice _ _ _ ih => exact ih
  | notify key id text _ ih => rcases notify_cases cfg _ key id text with is | is <;> rw [is] <;> exact ih
  | question _ _ _ _ _ _ _ ih => exact ih
  | @pollAsk _ _ s key written _ _ _ ih => rw [(pollAsk_step cfg s key written).shape]; exact ih
  | handAnswer _ _ _ _ _ _ _ ih => exact ih
  | @answer _ _ s key number text _ ih => rw [(answer_step cfg s key number text).shape]; exact ih
  | @closeAsked _ _ s env ready now lost _ ih => rw [(closeAsked_step cfg s env ready now lost).shape]; exact ih
  | readNotices _ _ ih => exact ih
  | cancelTask env key reason _ _ ih =>
    exact ⟨(cancelTask_arrivals cfg env _ key reason).records.trans ih.1,
      (cancelTask_arrivals cfg env _ key reason).replay.trans ih.2⟩
  | @deadline _ _ s env call seconds _ ih =>
    rcases deadline_cases cfg env s call seconds with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact ⟨(drive_arrivals cfg _ _ _ _).records.trans ih.1, (drive_arrivals cfg _ _ _ _).replay.trans ih.2⟩
  | _ => rename_i ih
         exact ⟨(drive_arrivals cfg _ _ _ _).records.trans ih.1, (drive_arrivals cfg _ _ _ _).replay.trans ih.2⟩

/-- The rows of the arrivals log an invocation began with are those its resume read, and stay
the record of its `Arrivals`. -/
theorem Reachable.records_began {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) :
    s.records = began.records ∧ began.records = began.arrivals.rows cfg.arrivalsFormat := by
  refine ⟨h.arrivals_began.1, ?_⟩
  rcases h.began_resumed with rfl | ⟨_, _, ended, env, appending, _, _, _, rfl⟩
  · rfl
  · rfl

/-! ## The run tells the driver of the tasks that started -/

theorem startedOf_suffix {log log' : List QueueEvent} (grew : log <:+ log') {key : Key}
    (started : startedOf log key = true) : startedOf log' key = true := by
  unfold startedOf at started ⊢
  obtain ⟨event, mem, its⟩ := List.any_eq_true.mp started
  exact List.any_eq_true.mpr ⟨event, grew.subset mem, its⟩

theorem drive_log (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (driver : FlowDriverState)
    (made : List Task) : s.queue.log <:+ (s.drive cfg env driver made).queue.log := by
  unfold drive
  dsimp only
  refine List.IsSuffix.trans ?_ (cancelEach_suffix cfg env _ _)
  rw [withQueue_log]
  exact extend_suffix _ _ _

/-- A call of the driver that adds no key started to those of the driver keeps each told of by the
queue's log. -/
theorem started_drive {cfg : PipelineConfig} {s : PipelineState} (env : PipelineEnv) {driver : FlowDriverState}
    (made : List Task) (keys : ∀ key ∈ driver.startedKeys, startedOf s.queue.log key = true) :
    ∀ key ∈ (s.drive cfg env driver made).driver.startedKeys, startedOf (s.drive cfg env driver made).queue.log key = true := by
  intro key mem
  rw [(drive_arrivals cfg env s driver made).startedKeys] at mem
  exact startedOf_suffix (drive_log cfg env s driver made) (keys key mem)

/-- In every state an invocation reaches, the queue's log tells of each key the driver holds as
started as started: the run tells the driver of a key only at its `start`, and the queue's log only
grows in an invocation. -/
theorem Reachable.started_logged {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) :
    ∀ key ∈ s.driver.startedKeys, startedOf s.queue.log key = true := by
  have same : ∀ {s : PipelineState} {driver : FlowDriverState},
      (∀ key ∈ s.driver.startedKeys, startedOf s.queue.log key = true) → driver.startedKeys = s.driver.startedKeys →
      ∀ key ∈ driver.startedKeys, startedOf s.queue.log key = true := fun ih eq key mem => ih key (eq ▸ mem)
  induction h with
  | start => intro _ mem; cases mem
  | @called _ _ s env call decl unit asked after node _ made _ ih =>
    rw [taskCall_called made]
    exact started_drive env _ (same (s := { s with graph := (s.graphCall call decl unit asked after).1, made := env.task :: s.made }) ih
      (FlowDriverState.add_startedKeys _ _ _ _))
  | @refused _ _ s env call decl unit asked after why _ refused ih =>
    rw [taskCall_refused refused]; exact ih
  | createTop env _ ih => exact started_drive env _ (same ih (FlowDriverState.create_startedKeys _ _))
  | create env _ _ _ ih => exact started_drive env _ (same ih (FlowDriverState.create_startedKeys _ _))
  | wait env _ _ _ _ ih => exact started_drive env _ (same ih (FlowDriverState.wait_startedKeys _ _ _))
  | waited env _ _ _ _ ih => exact started_drive env _ (same ih (FlowDriverState.waited_startedKeys _ _ _ _))
  | give env _ ih => exact started_drive env _ (same ih (FlowDriverState.give_startedKeys _))
  | cancelled env _ _ ih => exact started_drive env _ (same ih rfl)
  | ended env _ _ _ ih => exact started_drive env _ (same ih (FlowDriverState.ended_startedKeys _ _ _))
  | closeStuck env _ _ ih => exact started_drive env _ (same ih (FlowDriverState.closeStuck_startedKeys _ _))
  | endStuck env _ _ ih => exact started_drive env _ (same ih (FlowDriverState.endStuck_startedKeys _ _))
  | cancelRest env _ ih => exact started_drive env _ (same ih rfl)
  | closeRest env _ ih => exact started_drive env _ (same ih (FlowDriverState.closeRest_startedKeys _))
  | iterate env _ _ _ _ ih => exact started_drive env _ (same ih (FlowDriverState.iterate_startedKeys _ _ _))
  | nextRow env _ _ _ ih => exact started_drive env _ (same ih (FlowDriverState.nextRow_startedKeys _ _ _))
  | closeRows env _ _ ih => exact started_drive env _ (same ih (FlowDriverState.closeRows_startedKeys _ _))
  | arrivals env _ _ _ _ ih => exact started_drive env _ (same ih (FlowDriverState.arrivals_startedKeys _ _ _ _ _))
  | addSource env _ _ _ _ ih => exact started_drive env _ (same ih (FlowDriverState.addSource_startedKeys _ _ _))
  | nextArrival env _ _ _ ih => exact started_drive env _ (same ih (FlowDriverState.nextArrival_startedKeys _ _ _ _))
  | closeArrivals env _ _ ih => exact started_drive env _ (same ih (FlowDriverState.closeArrivals_startedKeys _ _))
  | @started _ _ s env key _ logged ih =>
    refine started_drive env _ fun other mem => ?_
    rcases FlowDriverState.started_keys s.driver key other mem with old | new
    · exact ih other old
    · rw [new]; exact logged
  | @pass _ _ s env _ ih =>
    intro key mem
    rw [(withQueue_arrivals cfg env _ _).startedKeys] at mem
    rw [withQueue_log]
    exact startedOf_suffix (pass_suffix _ _ _ _) (ih key mem)
  | @done _ _ s env id outcome waitS _ _ _ _ _ _ _ ih =>
    intro key mem
    rw [(withQueue_arrivals cfg env _ _).startedKeys] at mem
    rw [withQueue_log]
    exact startedOf_suffix (done_suffix _ _ _ _ _ _ _) (ih key mem)
  | @giveUp _ _ s env _ ih =>
    intro key mem
    rw [(withQueue_arrivals cfg env _ _).startedKeys] at mem
    rw [withQueue_log]
    exact startedOf_suffix (giveUp_suffix _ _) (ih key mem)
  | @cancelTask _ _ s env key reason _ _ ih =>
    intro other mem
    rw [(cancelTask_arrivals cfg env _ key reason).startedKeys] at mem
    exact startedOf_suffix (cancelTask_suffix cfg env s key reason) (ih other mem)
  | take _ _ _ _ _ _ ih => exact ih
  | ask _ _ _ _ _ ih => exact ih
  | emit _ _ _ _ _ _ ih => exact ih
  | @poll _ _ s key _ _ _ ih =>
    unfold PipelineState.poll
    split
    · exact ih
    · split
      · intro other mem
        have kept := FlowDriverState.emitted_startedKeys s.driver key
        exact ih other (kept ▸ mem)
      · exact ih
  | reserve _ _ _ _ ih => exact ih
  | stop _ ih => exact ih
  | settle _ _ _ _ ih => exact ih
  | personNotice _ _ _ ih => exact ih
  | notify key id text _ ih => rcases notify_cases cfg _ key id text with is | is <;> rw [is] <;> exact ih
  | question _ _ _ _ _ _ _ ih => exact ih
  | @pollAsk _ _ s key written _ _ _ ih => rw [(pollAsk_step cfg s key written).shape]; exact ih
  | handAnswer _ _ _ _ _ _ _ ih => exact ih
  | @answer _ _ s key number text _ ih => rw [(answer_step cfg s key number text).shape]; exact ih
  | @closeAsked _ _ s env ready now lost _ ih => rw [(closeAsked_step cfg s env ready now lost).shape]; exact ih
  | iterateAsks env _ _ _ _ ih => exact started_drive env _ (same ih rfl)
  | nextAsk env _ _ _ ih => exact started_drive env _ (same ih rfl)
  | closeAsks env _ _ ih => exact started_drive env _ (same ih rfl)
  | awaitOutcome env _ _ _ _ _ _ ih =>
    exact started_drive env _ (same ih (by rw [FlowDriverState.awaitOutcome_only _ _ _ _ _]))
  | @deadline _ _ s env call seconds _ ih =>
    rcases deadline_cases cfg env s call seconds with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact started_drive env _ (same ih (by rw [(FlowDriverState.deadline_only _ _ _ _).1]))
  | clock env _ ih => exact started_drive env _ (same ih rfl)
  | attach env _ ih => exact started_drive env _ (same ih rfl)
  | dueRecorded env _ ih => exact started_drive env _ (same ih rfl)
  | readNotices _ _ ih => exact ih
  | resume _ _ _ _ _ _ => intro _ mem; cases mem

/-! ## What the record holds -/

/-- The rows the run wrote of an `Arrivals` none of whose rows it lost are all those the driver
recorded of it. -/
theorem written_of_kept {lost : List (String × Nat × Nat)} {a : Arrivals}
    (kept : ∀ entry ∈ lost, ¬(entry.1 = a.call.id ∧ entry.2.1 = a.number)) :
    ∀ row : ArrivalRow, row.call = a.call.id → row.arrivals = a.number → writtenUnder lost row = true := by
  intro row call number
  unfold writtenUnder
  rw [Bool.not_eq_true']
  refine List.any_eq_false.mpr fun entry mem its => kept entry mem ?_
  simp only [Bool.and_eq_true, beq_iff_eq] at its
  exact ⟨its.1.1.trans call, its.1.2.trans number⟩

/-- In every state an invocation reaches, of each `Arrivals` of the invocation: it was given the
record that the arrivals log held for its flow call and number as the invocation began, as the
resume read it; while the run lost no row of it, what a reader reads of the arrivals log for that
flow call and number now is what the `Arrivals` gave, once it gave an item while it did not follow
its record, and else the record it was given, whose first items are those it gave. While it
follows its record, it gave no such item. -/
theorem Reachable.record_taken {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) :
    ∀ a ∈ s.driver.arrivalsMade,
      a.oracle = recordOf (began.arrivals.rows cfg.arrivalsFormat) a.call.id a.number
      ∧ ((∀ entry ∈ s.arrivalsLost, ¬(entry.1 = a.call.id ∧ entry.2.1 = a.number)) →
        recordOf (s.arrivals.rows cfg.arrivalsFormat) a.call.id a.number
          = (if s.driver.wrote a then a.taken else a.oracle))
      ∧ (s.driver.wrote a = false → a.taken <+: a.oracle)
      ∧ (a.follows = true → s.driver.wrote a = false) := by
  intro a mem
  have kept := h.arrivalsKept
  have agree := h.components.driver.arrivalsHold.agree
  obtain ⟨records, read⟩ := h.records_began
  have oracle := kept.oracles a mem
  refine ⟨by rw [oracle, records, read], fun none => ?_, (agree.each a mem).inRecord, (agree.each a mem).following⟩
  rw [kept.rows, recordOf_append, ← oracle,
    recordAfter_filter _ _ _ _ _ fun row _ call number => written_of_kept none row call number]
  exact agree.record a mem

/-- The rows of a list whose places are `start`, `start + 1`, … before a place `q` are its first
`q - start`. -/
theorem filter_places (q : Nat) : ∀ (rows : List ArrivalRow) (start : Nat),
    (∀ i row, rows[i]? = some row → row.place = start + i) →
    rows.filter (fun row => decide (row.place < q)) = rows.take (q - start) := by
  intro rows
  induction rows with
  | nil => intro _ _; simp
  | cons first rest ih =>
    intro start places
    have firstAt := places 0 first rfl
    have later : ∀ i row, rest[i]? = some row → row.place = (start + 1) + i := fun i row at_ => by
      rw [places (i + 1) row at_]; omega
    rw [List.filter_cons, ih (start + 1) later]
    by_cases below : start < q
    · rw [ite_eq_left (by simp [firstAt]; omega)]
      rw [show q - start = (q - (start + 1)) + 1 by omega, List.take_succ_cons]
    · rw [ite_eq_right (by simp [firstAt]; omega)]
      rw [show q - start = 0 by omega, show q - (start + 1) = 0 by omega]
      rfl

/-- In every state an invocation reaches, of each `Arrivals` of the invocation a row of which the
run lost, at the place `q` (a full disk; `PipelineEnv.arrivalsFail`): the `Arrivals` gave the item
at that place all the same, and what a reader reads of the arrivals log for its flow call and number
begins with the items it gave before that place. It holds nothing past it, for the run wrote no
later row of the `Arrivals`: it is those items; but when the lost row was the first the invocation
recorded of the `Arrivals`, so that no row of it reached the log in the invocation, it is the
record the `Arrivals` was given. -/
theorem Reachable.record_lost {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) :
    ∀ a ∈ s.driver.arrivalsMade, ∀ q, (a.call.id, a.number, q) ∈ s.arrivalsLost →
      q < a.taken.length
      ∧ a.taken.take q <+: recordOf (s.arrivals.rows cfg.arrivalsFormat) a.call.id a.number
      ∧ (recordOf (s.arrivals.rows cfg.arrivalsFormat) a.call.id a.number = a.taken.take q
        ∨ (recordOf (s.arrivals.rows cfg.arrivalsFormat) a.call.id a.number = a.oracle
          ∧ ∀ row ∈ (s.arrivals.rows cfg.arrivalsFormat).drop s.records.length,
            ¬(row.call = a.call.id ∧ row.arrivals = a.number))) := by
  intro a mem q lost
  have kept := h.arrivalsKept
  have laid := h.components.driver.rowsLaid
  have oracle := kept.oracles a mem
  obtain ⟨start, length, inRecord, places, takes⟩ := laid.recordAfter_take mem
  /- The lost row is one the driver recorded of the `Arrivals`, at a place from `start` on. -/
  obtain ⟨row, held, rowCall, rowNumber, rowPlace⟩ := kept.lostRows _ lost
  have recordedRow : row ∈ s.driver.recordedOf a :=
    List.mem_filter.mpr ⟨List.mem_reverse.mpr held, by simp [rowCall, rowNumber]⟩
  obtain ⟨i, rowAt⟩ := List.mem_iff_getElem?.mp recordedRow
  have iBelow := (List.getElem?_eq_some_iff.mp rowAt).1
  have qIs : q = start + i := by rw [← (places i row rowAt)]; exact rowPlace.symm
  /- Of the rows of the `Arrivals`, the run wrote those before `q`. -/
  have only : ∀ entry ∈ s.arrivalsLost, entry.1 = a.call.id → entry.2.1 = a.number → entry.2.2 = q := by
    intro entry entryMem call number
    have distinct := List.pairwise_map.mp kept.lostOnce
    have same := FlowDriverState.same_of_pairwise (f := fun entry : String × Nat × Nat => (entry.1, entry.2.1))
      distinct entryMem lost (by simp [call, number])
    rw [same]
  have writtenIs : ∀ r ∈ s.driver.recordedOf a, writtenUnder s.arrivalsLost r = decide (r.place < q) := by
    intro r rMem
    have ofA : r.call = a.call.id ∧ r.arrivals = a.number := by
      have := (List.mem_filter.mp rMem).2
      simpa using this
    unfold writtenUnder
    cases below : decide (r.place < q)
    · rw [Bool.not_eq_false']
      refine List.any_eq_true.mpr ⟨_, lost, ?_⟩
      simp only [ofA.1, ofA.2, beq_self_eq_true, Bool.true_and, decide_eq_true_eq]
      simpa using below
    · rw [Bool.not_eq_true']
      refine List.any_eq_false.mpr fun entry entryMem its => ?_
      simp only [Bool.and_eq_true, beq_iff_eq, decide_eq_true_eq] at its
      have isQ := only entry entryMem (its.1.1.trans ofA.1) (its.1.2.trans ofA.2)
      have : r.place < q := by simpa using below
      omega
  have readIs : recordOf (s.arrivals.rows cfg.arrivalsFormat) a.call.id a.number
      = recordAfter a.oracle ((s.driver.recordedOf a).take (q - start)) a.call.id a.number := by
    rw [kept.rows, recordOf_append, ← oracle, recordAfter_own, List.filter_filter]
    have commuted : (s.driver.arrivalRows.reverse.filter fun row =>
        (row.call == a.call.id && row.arrivals == a.number) && writtenUnder s.arrivalsLost row)
        = (s.driver.recordedOf a).filter (writtenUnder s.arrivalsLost) := by
      unfold FlowDriverState.recordedOf
      rw [List.filter_filter]
      exact List.filter_congr fun r _ => Bool.and_comm _ _
    rw [commuted, List.filter_congr writtenIs, filter_places q _ start places]
  rw [readIs, takes (q - start) (by omega)]
  refine ⟨by omega, ?_, ?_⟩
  · by_cases first : q - start = 0
    · rw [ite_eq_left first]
      rw [show q = start by omega]
      exact inRecord
    · rw [ite_eq_right first, show start + (q - start) = q by omega]
      exact List.prefix_refl _
  · by_cases first : q - start = 0
    · refine Or.inr ⟨ite_eq_left first, fun r rMem ofA => ?_⟩
      rw [kept.rows, List.drop_left] at rMem
      have recorded : r ∈ s.driver.recordedOf a :=
        List.mem_filter.mpr ⟨(List.mem_filter.mp rMem).1, by simp [ofA.1, ofA.2]⟩
      have written := (List.mem_filter.mp rMem).2
      rw [writtenIs r recorded] at written
      obtain ⟨j, rAt⟩ := List.mem_iff_getElem?.mp recorded
      have : r.place < q := by simpa using written
      rw [places j r rAt] at this
      omega
    · exact Or.inl (by rw [ite_eq_right first, show start + (q - start) = q by omega])

/-- A resume reads the arrivals log the earlier invocation left, and the row the run was appending
as it ended when every byte of it reached the disk; a row that did not is a line the reader cannot
read, and changes the record as a row the run lost does: the resume reads the rows before it. -/
theorem Reachable.resume_records {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (env : PipelineEnv) (appending : Option TaskResult) :
    (s.resume cfg env appending).records = s.arrivals.rows cfg.arrivalsFormat
      ++ match env.arrivalsCut with
        | some (row, written) => if (cfg.arrivalsFormat.render row).length ≤ written then [row] else []
        | none => [] := by
  have ended := h.arrivalsKept.ended
  show (s.arrivalsRead cfg env).rows cfg.arrivalsFormat = _
  unfold arrivalsRead
  cases cut : env.arrivalsCut with
  | none =>
    simp only [Option.map_none, Option.toList_none, Option.getD_none, List.append_nil]
    rw [show s.arrivals.append [] 0 = s.arrivals by simp [Log.append], Log.endLine_ended ended]
  | some entry =>
    obtain ⟨row, written⟩ := entry
    simp only [Option.map_some, Option.toList_some, Option.getD_some]
    have differ : ({ call := "", arrivals := 0, place := 0, item := { key := "" } } : ArrivalRow)
        ≠ { call := "", arrivals := 0, place := 1, item := { key := "" } } := by simp
    exact Log.rows_cut_ended cfg.arrivalsFormat s.arrivals ended row
      (RowFormat.render_ne_nil cfg.arrivalsFormat differ row) written

/-! ## Across invocations -/

/-- An `Arrivals` of a record the driver reaches is the one of its id. -/
theorem arrivalsOf_held {s : FlowDriverState} (h : FlowDriverState.ArrivalsAgree s) {a : Arrivals}
    (mem : a ∈ s.arrivalsMade) : s.arrivalsOf a.id = some a := by
  unfold FlowDriverState.arrivalsOf
  cases found : s.arrivalsMade.find? (·.id == a.id) with
  | none =>
    have := List.find?_eq_none.mp found a mem
    simp at this
  | some b =>
    have same := h.same_id (List.mem_of_find?_eq_some found) mem (by simpa using List.find?_some found)
    rw [same]

/-- Whether the queue's log tells of a task of `key` as started. -/
theorem startedOf_false {log : List QueueEvent} {key : Key}
    (unstarted : ∀ task attempt running slots, QueueEvent.start task attempt running slots ∈ log → task.key ≠ key) :
    startedOf log key = false := by
  unfold startedOf
  refine List.any_eq_false.mpr fun event mem its => ?_
  cases event with
  | start task attempt running slots =>
    exact unstarted task attempt running slots mem (by simpa using its)
  | _ => simp at its

/-- A key whose results the driver keeps or gave include a skipped one has a skipped result. -/
theorem skippedOf_of_mem {d : FlowDriverState} {key : Key} {n m : Nat} {reason : Option String}
    (mem : ({ key := key, stop := Stop.skipped, emitted := n, asked := m, reason := reason } : FlowResult)
      ∈ d.resultsOf key) :
    d.skippedOf key = true := by
  obtain ⟨held, _⟩ := FlowDriverState.mem_resultsOf.mp mem
  unfold FlowDriverState.skippedOf
  simp only [Bool.or_eq_true, List.any_eq_true, Bool.and_eq_true, beq_iff_eq]
  rcases held with kept | replayed | given
  · exact Or.inl (Or.inr ⟨_, kept, rfl, rfl⟩)
  · obtain ⟨entry, entryMem, is⟩ := List.mem_map.mp replayed
    exact Or.inl (Or.inl ⟨entry, entryMem, by rw [is], by rw [is]⟩)
  · exact Or.inr ⟨_, given, rfl, rfl⟩

/-- The run marks a result or a row of a task the resume skipped with the attempt the skip gives: the
id of the key's last journal row as the invocation began, for its result, and, for its row numbered
`n`, the life that row names, followed back to the life the row was first emitted in
(`Emitted.firstLife`). -/
theorem markOf_skipped {cfg : PipelineConfig} {s : PipelineState} {item : ArrivalItem}
    (notice : item.notice = none) (ask : item.ask = none) (deadline : item.deadline = none)
    (skipped : s.skippedKey item.key = true) :
    s.markOf cfg item = match item.row with
      | some n => ((s.lastRows.find? (·.key == item.key)).bind (·.emittedLife)).map fun life =>
        .life (Emitted.firstLife (s.emittedOf cfg item.key) life n)
      | none => (s.lastRows.find? (·.key == item.key)).map fun row => .attempt row.attemptId := by
  unfold markOf
  rw [notice]
  dsimp only
  rw [deadline]
  dsimp only
  rw [ite_eq_left skipped, ask]
  cases item.row <;> rfl

/-- A task whose result the queue's log tells of as skipped is a skipped key. -/
theorem skippedKey_of {s : PipelineState} {result : TaskResult} (finished : QueueEvent.finished result ∈ s.queue.log)
    (skipped : result.stop = Stop.skipped) : s.skippedKey result.task.key = true := by
  unfold skippedKey
  exact List.any_eq_true.mpr ⟨_, finished, by simp [skipped]⟩

/-- Across invocations, an `Arrivals` takes the record of the earlier invocation, in its order,
while the record's items can be had from it, and goes on in the order its items arrive where one
cannot. Of an `Arrivals` of an invocation that follows its record, where the record names a result
or a row at its place (an outcome: `Reachable.arrivals_take_outcome`; a deadline:
`Pipeline/Pipeline/Deadlines.lean`), when the flow code had added,
by then, the source of that item, so that the item is
the next of one of its sources (`offers`, which flow code's determinism gives: the flow code adds
the same sources in the same order as it did in the invocation that recorded the item), and the
resume skipped the item's task (`Invocations.skipped_given`): the `Arrivals` was given the record
the resume read for its flow call and number; the run marks the item with the attempt the skip
gives, the place of the key's last journal row as the invocation began, a row the resume read, for
a result, and the life that row names, followed back to the life the row was first emitted in
(`Emitted.firstLife`), for a row; and when its flow code asks it for its next item,
one of three. It gives that item, still following the record, for the record marks that attempt: the
item is the attempt the record's invocation gave. Or, while the item's task gave no result, it waits,
still following the record: the task did not start in the invocation, and its result is the skipped
one. Or the skipped task's result was given and the item cannot be had from the record: it is a row
past those the skipped result counts, or the record marks another attempt than the skip gives, as
when a later invocation ran the task again. The `Arrivals` then stops following its record there and
gives its next item in the order its items arrived (`liveNext`), which `Reachable.nextArrival_item`
says is one of its items that the driver gave, and which the driver records. -/
theorem Invocations.arrivals_take_record {cfg : PipelineConfig}
    {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState}
    (chain : Invocations cfg done began) (apart : ∀ inv ∈ done, (inv.2.1.map (·.id)).Nodup)
    {ids : List Task} {s : PipelineState} (h : Reachable cfg began ids s) (here : (ids.map (·.id)).Nodup)
    {a : Arrivals} (mem : a ∈ s.driver.arrivalsMade) (opened : a.state = .«open») (follows : a.follows = true)
    {item : ArrivalItem} (at_ : a.oracle[a.taken.length]? = some item) (sourced : s.driver.offers a item = true)
    (notice : item.notice = none) (ask : item.ask = none) (deadline : item.deadline = none)
    {result : TaskResult} (finished : QueueEvent.finished result ∈ s.queue.log) (skipped : result.stop = Stop.skipped)
    (its : result.task.key = item.key) :
    a.oracle = recordOf (began.arrivals.rows cfg.arrivalsFormat) a.call.id a.number
      ∧ (∃ row, s.lastRows.find? (·.key == item.key) = some row ∧ row ∈ journalRows cfg.format began.journal
          ∧ s.markOf cfg item = match item.row with
            | some n => row.emittedLife.map fun life => .life (Emitted.firstLife (s.emittedOf cfg item.key) life n)
            | none => some (.attempt row.attemptId))
      ∧ (((s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).2 = .item item
          ∧ (s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).1.arrivalsOf a.id
            = some { a with taken := a.taken ++ [item], follows := true, waiting := false }
          ∧ a.markAt.isSome ∧ s.markOf cfg item = a.markAt)
        ∨ ((s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).2 = .waits
          ∧ (s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).1.arrivalsOf a.id
            = some { a with waiting := true }
          ∧ s.driver.isDone item.key = false)
        ∨ (s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id = s.driver.liveNext (s.arrivalsEnv cfg) a false
          ∧ s.driver.isDone item.key = true
          ∧ ((s.driver.givenItem item = false ∧ ∃ m, item.row = some m ∧ ∀ r ∈ s.driver.resultsOf item.key, r.emitted ≤ m)
            ∨ ¬(a.markAt.isSome ∧ s.markOf cfg item = a.markAt)))) := by
  have agree := h.components.driver.arrivalsHold.agree
  have found := arrivalsOf_held agree mem
  obtain ⟨row, rowFound, rowRead, n, _, inResults, every, unstarted, unpolled, _, whole, _⟩ :=
    chain.skipped_given apart h here finished skipped
  have skippedKeyIs : s.skippedKey item.key = true := its ▸ skippedKey_of finished skipped
  rw [its] at inResults every unstarted whole rowFound unpolled
  have uncarried : (s.arrivalsEnv cfg).carriedRow item = false := by
    simp only [ArrivalsEnv.carriedRow, carriedBelow, arrivalsEnv, carriedOf, unpolled]
    cases item.row <;> simp
  have notStarted : startedOf s.queue.log item.key = false := startedOf_false unstarted
  have skippedOf : s.driver.skippedOf item.key = true := skippedOf_of_mem inResults
  have marked : s.markOf cfg item = match item.row with
      | some n => row.emittedLife.map fun life => .life (Emitted.firstLife (s.emittedOf cfg item.key) life n)
      | none => some (.attempt row.attemptId) := by
    rw [markOf_skipped notice ask deadline skippedKeyIs, rowFound]
    cases item.row <;> rfl
  have unfolded : s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id
      = if s.driver.offers a item && s.driver.fromRecord (s.arrivalsEnv cfg) item a.markAt then
          (s.driver.takeItem (s.arrivalsEnv cfg) a item true, .item item)
        else if !s.driver.offers a item || s.driver.lost (s.arrivalsEnv cfg) item a.markAt then
          s.driver.liveNext (s.arrivalsEnv cfg) a false
        else (s.driver.setArrivals a.id fun b => { b with waiting := true }, .waits) := by
    unfold FlowDriverState.nextArrival
    rw [found]
    simp only [bne_self_eq_false, opened, Bool.false_eq_true, ↓reduceIte, follows, Bool.not_true, at_]
  refine ⟨(h.record_taken a mem).1, ⟨row, rowFound, rowRead, marked⟩, ?_⟩
  have envMark : (s.arrivalsEnv cfg).markOf item = s.markOf cfg item := rfl
  have envStarted : s.driver.startedKeys.contains item.key = false := by
    cases has : s.driver.startedKeys.contains item.key
    · rfl
    · have logged := h.started_logged item.key (List.contains_iff_mem.mp has)
      rw [notStarted] at logged
      cases logged
  cases recorded : s.driver.fromRecord (s.arrivalsEnv cfg) item a.markAt
  · cases isDone : s.driver.isDone item.key
    · have unlost : s.driver.lost (s.arrivalsEnv cfg) item a.markAt = false := by
        unfold FlowDriverState.lost
        rw [notice, deadline, uncarried]
        simp only [Option.isSome_none, Bool.or_self, Bool.false_eq_true, ↓reduceIte]
        rw [envStarted, isDone]
        rfl
      rw [unfolded, ite_eq_right (by simp [recorded]), ite_eq_right (by simp [sourced, unlost])]
      refine Or.inr (Or.inl ⟨rfl, ?_, rfl⟩)
      have keeps : ∀ b : Arrivals, (if b.id == a.id then { b with waiting := true } else b).id = b.id :=
        fun b => by split <;> rfl
      rw [FlowDriverState.arrivalsOf_map (s := s.driver) _ keeps rfl, found]
      simp
    · have lost : s.driver.lost (s.arrivalsEnv cfg) item a.markAt = true := by
        unfold FlowDriverState.lost
        rw [notice, deadline, uncarried]
        simp only [Option.isSome_none, Bool.or_self, Bool.false_eq_true, ↓reduceIte]
        rw [envStarted, isDone, recorded]
        rfl
      rw [unfolded, ite_eq_right (by simp [recorded]), ite_eq_left (by simp [lost])]
      refine Or.inr (Or.inr ⟨rfl, rfl, ?_⟩)
      unfold FlowDriverState.fromRecord at recorded
      rw [skippedOf, uncarried, Bool.or_false, Bool.or_true, Bool.and_true, envMark] at recorded
      cases given : s.driver.givenItem item
      · refine Or.inl ⟨rfl, ?_⟩
        have counted : item.counted = true := by simp [ArrivalItem.counted, notice, ask, deadline]
        rw [FlowDriverState.givenItem_counted _ counted] at given
        cases rowIs : item.row with
        | none =>
          simp [rowIs, isDone] at given
        | some m =>
          rw [rowIs] at given
          have past : s.driver.rowsGiven item.key ≤ m := by simpa using given
          refine ⟨m, rfl, fun r held => ?_⟩
          rw [every r held]
          dsimp only
          rw [← whole isDone]
          exact past
      · rw [given, Bool.true_and] at recorded
        refine Or.inr fun both => ?_
        rw [both.1, both.2] at recorded
        simp at recorded
  · rw [unfolded, ite_eq_left (by simp [sourced, recorded])]
    unfold FlowDriverState.fromRecord at recorded
    simp only [Bool.and_eq_true, beq_iff_eq] at recorded
    refine Or.inl ⟨rfl, ?_, recorded.2.1, by rw [← envMark]; exact recorded.2.2⟩
    have keeps : ∀ b : Arrivals,
        (if b.id == a.id then { b with taken := b.taken ++ [item], follows := true, waiting := false } else b).id = b.id :=
      fun b => by split <;> rfl
    rw [FlowDriverState.arrivalsOf_map (s := s.driver) _ keeps rfl, found]
    simp

/-- An `Arrivals` takes an outcome from its record only when the run gave the outcome and marks the
notice the record marks. Of an `Arrivals` that follows its record, where the record names the outcome
of the `place`-th notice flow code sent the task of `key` at its place, when the flow code had added
that outcome as a source by then (`offers`, flow code's determinism): the `Arrivals` was given the
record the resume read for its flow call and number; and when its flow code asks it for its next
item, one of three. It gives the outcome, still following the record, once the run gave it to the
flow code, which it does as it knows the outcome (`Reachable.outcomes_given`), and the notice has the
ticket the record marks: the number of the same notice in the task's notices log, whose outcome is
final once decided, or the same refusal, which is the outcome. Or, while the run did not give the
outcome, it waits, still following the record. Or the run gave the outcome and the notice has another
ticket than the record marks, or the record marks none: a notice with no id that flow code sent
again, which is a new notice or a refusal, or a notice to a task that a later invocation ran again,
in a life of its own. It stops following its record there and gives its next item in the order its
items arrived (`liveNext`). -/
theorem Reachable.arrivals_take_outcome {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s)
    {a : Arrivals} (mem : a ∈ s.driver.arrivalsMade) (opened : a.state = .«open») (follows : a.follows = true)
    {key : Key} {place : Nat} (at_ : a.oracle[a.taken.length]? = some (outcomeItem key place))
    (sourced : s.driver.offers a (outcomeItem key place) = true) :
    a.oracle = recordOf (began.arrivals.rows cfg.arrivalsFormat) a.call.id a.number
      ∧ (((s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).2 = .item (outcomeItem key place)
          ∧ (s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).1.arrivalsOf a.id
            = some { a with taken := a.taken ++ [outcomeItem key place], follows := true, waiting := false }
          ∧ outcomeItem key place ∈ s.driver.gave
          ∧ ∃ t, a.markAt = some (.notice t) ∧ s.noticeMark key place = some (.notice t))
        ∨ ((s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).2 = .waits
          ∧ (s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).1.arrivalsOf a.id
            = some { a with waiting := true }
          ∧ outcomeItem key place ∉ s.driver.gave)
        ∨ (s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id = s.driver.liveNext (s.arrivalsEnv cfg) a false
          ∧ outcomeItem key place ∈ s.driver.gave
          ∧ ¬(a.markAt.isSome ∧ s.noticeMark key place = a.markAt))) := by
  have agree := h.components.driver.arrivalsHold.agree
  have found := arrivalsOf_held agree mem
  have unfolded : s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id
      = if s.driver.offers a (outcomeItem key place)
            && s.driver.fromRecord (s.arrivalsEnv cfg) (outcomeItem key place) a.markAt then
          (s.driver.takeItem (s.arrivalsEnv cfg) a (outcomeItem key place) true, .item (outcomeItem key place))
        else if !s.driver.offers a (outcomeItem key place)
            || s.driver.lost (s.arrivalsEnv cfg) (outcomeItem key place) a.markAt then
          s.driver.liveNext (s.arrivalsEnv cfg) a false
        else (s.driver.setArrivals a.id fun b => { b with waiting := true }, .waits) := by
    unfold FlowDriverState.nextArrival
    rw [found]
    simp only [bne_self_eq_false, opened, Bool.false_eq_true, ↓reduceIte, follows, Bool.not_true, at_]
  have envMark : (s.arrivalsEnv cfg).markOf (outcomeItem key place) = s.noticeMark key place := rfl
  have given : s.driver.givenItem (outcomeItem key place) = s.driver.gave.contains (outcomeItem key place) := rfl
  refine ⟨(h.record_taken a mem).1, ?_⟩
  cases recorded : s.driver.fromRecord (s.arrivalsEnv cfg) (outcomeItem key place) a.markAt
  · cases has : s.driver.gave.contains (outcomeItem key place)
    · have unlost : s.driver.lost (s.arrivalsEnv cfg) (outcomeItem key place) a.markAt = false := by
        show (s.driver.givenItem (outcomeItem key place) && _) = false
        rw [given, has, Bool.false_and]
      rw [unfolded, ite_eq_right (by simp [recorded]), ite_eq_right (by simp [sourced, unlost])]
      refine Or.inr (Or.inl ⟨rfl, ?_, by simpa using has⟩)
      have keeps : ∀ b : Arrivals, (if b.id == a.id then { b with waiting := true } else b).id = b.id :=
        fun b => by split <;> rfl
      rw [FlowDriverState.arrivalsOf_map (s := s.driver) _ keeps rfl, found]
      simp
    · have lost : s.driver.lost (s.arrivalsEnv cfg) (outcomeItem key place) a.markAt = true := by
        show (s.driver.givenItem (outcomeItem key place) && !_) = true
        rw [given, has, recorded]
        rfl
      rw [unfolded, ite_eq_right (by simp [recorded]), ite_eq_left (by simp [lost])]
      refine Or.inr (Or.inr ⟨rfl, by simpa using has, fun both => ?_⟩)
      have : s.driver.fromRecord (s.arrivalsEnv cfg) (outcomeItem key place) a.markAt = true := by
        show (s.driver.givenItem (outcomeItem key place) && (true || _) && (a.markAt.isSome && _)) = true
        rw [given, has, envMark, both.1, both.2]
        simp
      rw [recorded] at this
      cases this
  · rw [unfolded, ite_eq_left (by simp [sourced, recorded])]
    have shape : s.driver.gave.contains (outcomeItem key place) = true ∧ a.markAt.isSome = true
        ∧ s.noticeMark key place = a.markAt := by
      have := recorded
      change (s.driver.givenItem (outcomeItem key place) && (true || _)
        && (a.markAt.isSome && (s.arrivalsEnv cfg).markOf (outcomeItem key place) == a.markAt)) = true at this
      rw [given, envMark] at this
      simpa using this
    obtain ⟨has, marked, same⟩ := shape
    obtain ⟨m, isM⟩ := Option.isSome_iff_exists.mp marked
    have notice : ∃ t, s.noticeMark key place = some (.notice t) := by
      unfold noticeMark at same ⊢
      cases ticketed : ((s.notesTo key)[place]?).bind (·.ticket) with
      | none => simp [ticketed, isM] at same
      | some t => exact ⟨t, rfl⟩
    obtain ⟨t, isT⟩ := notice
    refine Or.inl ⟨rfl, ?_, by simpa using has, t, by rw [← same, isT], isT⟩
    have keeps : ∀ b : Arrivals,
        (if b.id == a.id then { b with taken := b.taken ++ [outcomeItem key place], follows := true, waiting := false }
          else b).id = b.id :=
      fun b => by split <;> rfl
    rw [FlowDriverState.arrivalsOf_map (s := s.driver) _ keeps rfl, found]
    simp

/-- The run remembers, of the result of each attempt the queue reports, the id of the journal row it
makes of it, whether or not the append writes it whole. -/
theorem handle_result_attempted (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (r : TaskResult)
    (attempt : Nat) :
    (handle cfg env s (.result r attempt)).attempted.lookup r.task.key = some (env.attemptId r) := by
  simp [handle, PipelineState.rowOf, recordAttempt]

/-- In the invocation that records: each row a read of an `Arrivals` has the run write to the
arrivals log names the attempt of the item the read gave the flow code then (`markOf`): of a result,
the id of the journal row the run made of the key's last attempt (`attempted`, `Journal.attempt_of`),
or, for a task the resume skipped, of the row it skipped the task on; of a row, the life of the rows
the task gave. -/
theorem Reachable.arrivals_marked {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (env : PipelineEnv) (call : FlowCallPath) (id : Nat) :
    ∀ row ∈ ((s.drive cfg env (s.driver.nextArrival (s.arrivalsEnv cfg) call id).1).arrivals.rows
        cfg.arrivalsFormat).drop (s.arrivals.rows cfg.arrivalsFormat).length,
      row.mark = s.markOf cfg row.item := by
  intro row mem
  have ended := h.arrivalsKept.ended
  let driver := (s.driver.nextArrival (s.arrivalsEnv cfg) call id).1
  rw [(drive_arrivals cfg env s driver []).arrivals] at mem
  show row.mark = (s.arrivalsEnv cfg).markOf row.item
  have fromFresh : row ∈ s.freshRows driver := by
    cases fail : env.arrivalsFail
    · have logIs : (s.withDriver cfg env driver).arrivals
          = s.arrivals.changeRows cfg.arrivalsFormat fun rows => rows ++ s.freshRows driver := by
        show (if env.arrivalsFail then _ else _) = _
        rw [fail]; rfl
      rw [logIs, Log.changeRows_rows cfg.arrivalsFormat s.arrivals ended (fun rows => rows ++ s.freshRows driver)
        (List.prefix_append _ _), List.drop_left] at mem
      exact mem
    · have logIs : (s.withDriver cfg env driver).arrivals = s.arrivals := by
        show (if env.arrivalsFail then _ else _) = _
        rw [fail]; rfl
      rw [logIs, List.drop_length] at mem
      cases mem
  unfold freshRows at fromFresh
  have newer := (List.mem_filter.mp fromFresh).1
  rcases FlowDriverState.nextArrival_rows s.driver (s.arrivalsEnv cfg) call id with same | ⟨new, grown⟩
  · rw [show driver.arrivalRows = s.driver.arrivalRows from same, newerRows_same] at newer
    cases newer
  · rw [show driver.arrivalRows = new :: s.driver.arrivalRows from grown, newerRows_cons] at newer
    rw [List.mem_singleton.mp newer]
    exact FlowDriverState.nextArrival_new_row _ _ _ _ grown

/-- In the next invocation: while a resume follows the record, an item an `Arrivals` gives from its
record is of the attempt the record marks, which is the attempt the resume skipped the task on
(`Invocations.skipped_reuses`): the record marks the id of the key's last journal row as the
invocation began, for a result, and, for a row, the life of emitted rows that row names, followed
back to the life the row was first emitted in (`Emitted.firstLife`). -/
theorem Invocations.arrivals_same_attempt {cfg : PipelineConfig}
    {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState}
    (chain : Invocations cfg done began) (apart : ∀ inv ∈ done, (inv.2.1.map (·.id)).Nodup)
    {ids : List Task} {s : PipelineState} (h : Reachable cfg began ids s) (here : (ids.map (·.id)).Nodup)
    {a : Arrivals} (mem : a ∈ s.driver.arrivalsMade) (opened : a.state = .«open») (follows : a.follows = true)
    {item : ArrivalItem} (at_ : a.oracle[a.taken.length]? = some item) (sourced : s.driver.offers a item = true)
    (notice : item.notice = none) (ask : item.ask = none) (deadline : item.deadline = none)
    {result : TaskResult} (finished : QueueEvent.finished result ∈ s.queue.log) (skipped : result.stop = Stop.skipped)
    (its : result.task.key = item.key)
    (gives : (s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).2 = .item item)
    (still : ∀ b, (s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).1.arrivalsOf a.id = some b → b.follows = true) :
    ∃ row, s.lastRows.find? (·.key == item.key) = some row ∧ row ∈ journalRows cfg.format began.journal
      ∧ a.markAt = match item.row with
        | some n => row.emittedLife.map fun life => .life (Emitted.firstLife (s.emittedOf cfg item.key) life n)
        | none => some (.attempt row.attemptId) := by
  obtain ⟨_, ⟨row, rowFound, rowRead, marked⟩, cases⟩ :=
    chain.arrivals_take_record apart h here mem opened follows at_ sourced notice ask deadline finished skipped its
  refine ⟨row, rowFound, rowRead, ?_⟩
  rcases cases with ⟨_, _, _, markEq⟩ | ⟨waits, _⟩ | ⟨live, _, _⟩
  · rw [← markEq, marked]
  · rw [waits] at gives; cases gives
  · rw [live] at gives still
    rcases FlowDriverState.liveNext_cases s.driver (s.arrivalsEnv cfg) a false with ⟨x, _, is⟩ | ⟨_, _, is⟩ | ⟨_, _, is⟩
      <;> rw [is] at gives still
    · have found := arrivalsOf_held h.components.driver.arrivalsHold.agree mem
      have keeps : ∀ b : Arrivals,
          (if b.id == a.id then { b with taken := b.taken ++ [x], follows := false, waiting := false } else b).id = b.id :=
        fun b => by split <;> rfl
      have after := still { a with taken := a.taken ++ [x], follows := false, waiting := false }
        (by rw [FlowDriverState.arrivalsOf_map (s := s.driver) _ keeps rfl, found]; simp)
      cases after
    · cases gives
    · cases gives

/-- Promise 13, across invocations: while a resume follows the record, the flow code reads what it
read before. Take a read of an `Arrivals` in an earlier invocation (`s₀`) that had the run write the
row `R` of the result it gave, and the record of the current invocation, whose mark at the place of
an `Arrivals` of the same flow call and number is that of `R`. When the `Arrivals` gives that result
from its record and still follows it, the attempt the earlier invocation named for the result it gave
(`markOf`: the id of the journal row it made of the result, or skipped the task on) is the attempt of
the journal row the resume skipped the task on (`Invocations.skipped_reuses`); and since the ids the
run makes do not collide (`apartIds`), the row of the journal that holds that id is that row. -/
theorem Invocations.arrivals_read_before {cfg : PipelineConfig}
    {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState}
    (chain : Invocations cfg done began) (apart : ∀ inv ∈ done, (inv.2.1.map (·.id)).Nodup)
    {ids : List Task} {s : PipelineState} (h : Reachable cfg began ids s) (here : (ids.map (·.id)).Nodup)
    {a : Arrivals} (mem : a ∈ s.driver.arrivalsMade) (opened : a.state = .«open») (follows : a.follows = true)
    {item : ArrivalItem} (at_ : a.oracle[a.taken.length]? = some item) (sourced : s.driver.offers a item = true)
    (result_ : item.row = none) (notice : item.notice = none) (ask : item.ask = none) (deadline : item.deadline = none)
    {result : TaskResult} (finished : QueueEvent.finished result ∈ s.queue.log) (skipped : result.stop = Stop.skipped)
    (its : result.task.key = item.key)
    (gives : (s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).2 = .item item)
    (still : ∀ b, (s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).1.arrivalsOf a.id = some b → b.follows = true)
    {began₀ : PipelineState} {ids₀ : List Task} {s₀ : PipelineState} (h₀ : Reachable cfg began₀ ids₀ s₀)
    (env₀ : PipelineEnv) (call₀ : FlowCallPath) (id₀ : Nat) {R : ArrivalRow}
    (written : R ∈ ((s₀.drive cfg env₀ (s₀.driver.nextArrival (s₀.arrivalsEnv cfg) call₀ id₀).1).arrivals.rows
        cfg.arrivalsFormat).drop (s₀.arrivals.rows cfg.arrivalsFormat).length)
    (sameItem : R.item = item)
    (placed : (marksOf (began.arrivals.rows cfg.arrivalsFormat) a.call.id a.number)[a.taken.length]? = some R.mark)
    (apartIds : ∀ R₁ ∈ journalRows cfg.format began.journal, ∀ R₂ ∈ journalRows cfg.format began.journal,
      R₁.attemptId = R₂.attemptId → R₁ = R₂) :
    ∃ row, s.lastRows.find? (·.key == item.key) = some row ∧ row ∈ journalRows cfg.format began.journal
      ∧ s₀.markOf cfg item = some (.attempt row.attemptId)
      ∧ ∀ R' ∈ journalRows cfg.format began.journal, s₀.markOf cfg item = some (.attempt R'.attemptId) → R' = row := by
  obtain ⟨row, rowFound, rowRead, markAt⟩ :=
    chain.arrivals_same_attempt apart h here mem opened follows at_ sourced notice ask deadline finished skipped its gives
      still
  rw [result_] at markAt
  have marks := h.arrivalsKept.marks a mem
  rw [h.records_began.1, h.records_began.2] at marks
  have recorded : a.markAt = R.mark := by
    unfold Arrivals.markAt
    rw [marks, placed]
    rfl
  have named : s₀.markOf cfg item = some (.attempt row.attemptId) := by
    rw [← sameItem, ← h₀.arrivals_marked env₀ call₀ id₀ R written, ← recorded, markAt]
  refine ⟨row, rowFound, rowRead, named, fun R' held same => ?_⟩
  rw [named] at same
  simp only [Option.some.injEq, ArrivalMark.attempt.injEq] at same
  exact apartIds R' held row rowRead same.symm

/-- Across invocations, an outcome follows its record only to the same ticket. Take a read of an
`Arrivals` in an earlier invocation (`s₀`) that had the run write the row `R` of the outcome of the
`place`-th notice flow code sent the task of `key`, and the record of the current invocation, whose
mark at the place of an `Arrivals` of the same flow call and number is that of `R`. When that
`Arrivals` gives the outcome from its record and still follows it, the notice flow code sent in the
current invocation has the ticket that the notice of the earlier invocation had as the row was
written (`noticeMark`). A log keeps its rows across invocations, and a number is a notice's place
among the notices the log holds: it is the same notice, sent again with its id to a task the resume
skipped, whose outcome the log decided once and for good (`Notices.Reachable.outcome_final`). A
refusal is the outcome itself (`Reachable.refusal_read_before`). -/
theorem Reachable.outcome_read_before {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s)
    {a : Arrivals} (mem : a ∈ s.driver.arrivalsMade) (opened : a.state = .«open») (follows : a.follows = true)
    {key : Key} {place : Nat} (at_ : a.oracle[a.taken.length]? = some (outcomeItem key place))
    (sourced : s.driver.offers a (outcomeItem key place) = true)
    (gives : (s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).2 = .item (outcomeItem key place))
    (still : ∀ b, (s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).1.arrivalsOf a.id = some b → b.follows = true)
    {began₀ : PipelineState} {ids₀ : List Task} {s₀ : PipelineState} (h₀ : Reachable cfg began₀ ids₀ s₀)
    (env₀ : PipelineEnv) (call₀ : FlowCallPath) (id₀ : Nat) {R : ArrivalRow}
    (written : R ∈ ((s₀.drive cfg env₀ (s₀.driver.nextArrival (s₀.arrivalsEnv cfg) call₀ id₀).1).arrivals.rows
        cfg.arrivalsFormat).drop (s₀.arrivals.rows cfg.arrivalsFormat).length)
    (sameItem : R.item = outcomeItem key place)
    (placed : (marksOf (began.arrivals.rows cfg.arrivalsFormat) a.call.id a.number)[a.taken.length]? = some R.mark) :
    ∃ t, s₀.noticeMark key place = some (.notice t) ∧ s.noticeMark key place = some (.notice t) := by
  obtain ⟨_, cases⟩ := h.arrivals_take_outcome mem opened follows at_ sourced
  have marks := h.arrivalsKept.marks a mem
  rw [h.records_began.1, h.records_began.2] at marks
  have recorded : a.markAt = R.mark := by
    unfold Arrivals.markAt
    rw [marks, placed]
    rfl
  have named : s₀.noticeMark key place = R.mark := by
    have := h₀.arrivals_marked env₀ call₀ id₀ R written
    rw [sameItem] at this
    exact this.symm
  rcases cases with ⟨_, _, _, n, markAt, now⟩ | ⟨waits, _⟩ | ⟨live, _, _⟩
  · exact ⟨n, by rw [named, ← recorded, markAt], now⟩
  · rw [waits] at gives; cases gives
  · exfalso
    rw [live] at gives still
    have found := arrivalsOf_held h.components.driver.arrivalsHold.agree mem
    rcases FlowDriverState.liveNext_cases s.driver (s.arrivalsEnv cfg) a false with ⟨x, _, is⟩ | ⟨_, _, is⟩ | ⟨_, _, is⟩
      <;> rw [is] at gives still
    · have keeps : ∀ b : Arrivals,
          (if b.id == a.id then { b with taken := b.taken ++ [x], follows := false, waiting := false } else b).id = b.id :=
        fun b => by split <;> rfl
      have after := still { a with taken := a.taken ++ [x], follows := false, waiting := false }
        (by rw [FlowDriverState.arrivalsOf_map (s := s.driver) _ keeps rfl, found]; simp)
      cases after
    · cases gives
    · cases gives

/-- In every state a run reaches, an `Arrivals` that waits is not one whose next read would not wait
(`FlowDriverState.goesOn`): the run tells the driver of each task the queue starts, and the driver
wakes each `Arrivals` that waits as soon as it can take an item or must leave its record. -/
theorem Reachable.arrivals_woken {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) :
    ∀ a ∈ s.driver.arrivalsMade, a.waiting = true → s.driver.goesOn a = false :=
  h.components.driver.waiting_woken


/-! ## The run gives an outcome as it knows it -/

/-- The run gave the flow code the outcome of each notice flow code sent in the invocation whose
outcome it knows (`knownOutcome`), as the item of its task's key and its place among the notices flow
code sent the task (`outcomeItem`, `noticePlace`). -/
def OutcomesGiven (cfg : PipelineConfig) (s : PipelineState) : Prop :=
  ∀ i note, s.notes[i]? = some note → (s.knownOutcome cfg i).isSome = true →
    outcomeItem note.key (s.noticePlace i) ∈ s.driver.gave

/-- What a read of a notices log gives the flow code: the outcomes the run knows after it, that the
driver did not give. -/
theorem readNotices_gave (s : PipelineState) (cfg : PipelineConfig) (key : Key) :
    (s.readNotices cfg key).driver.gave
      = s.driver.gave ++ s.driver.freshOutcomes ((s.readNotices cfg key).knownOutcomes cfg) := rfl

/-- A read of a notices log gives the flow code every outcome the run knows after it, in the step
that lets the run know it. -/
theorem OutcomesGiven.readNotices (s : PipelineState) (cfg : PipelineConfig) (key : Key) :
    OutcomesGiven cfg (s.readNotices cfg key) := by
  intro i note held known
  have lt : i < (s.readNotices cfg key).notes.length := (List.getElem?_eq_some_iff.mp held).1
  have inHandles : i ∈ (s.readNotices cfg key).knownHandles cfg :=
    List.mem_filter.mpr ⟨List.mem_range.mpr lt, known⟩
  have inKnown : (note.key, (s.readNotices cfg key).noticePlace i) ∈ (s.readNotices cfg key).knownOutcomes cfg :=
    List.mem_filterMap.mpr ⟨i, inHandles, by rw [held]; rfl⟩
  rw [readNotices_gave]
  by_cases old : outcomeItem note.key ((s.readNotices cfg key).noticePlace i) ∈ s.driver.gave
  · exact List.mem_append_left _ old
  · refine List.mem_append_right _ (List.mem_filter.mpr ⟨List.mem_map.mpr ⟨_, inKnown, rfl⟩, ?_⟩)
    simpa using old

/-- A step that reads nothing, keeps `notes`, appends to the notices logs and gives items after those
given keeps the outcomes given: the run knows no outcome it did not know. -/
theorem OutcomesGiven.quiet {cfg : PipelineConfig} {s t : PipelineState} (h : OutcomesGiven cfg s)
    (within : ReadWithin cfg s) (logs : ∀ key, s.noticesOf cfg key <+: t.noticesOf cfg key) (notes : t.notes = s.notes)
    (read : t.noticesRead = s.noticesRead) (gave : s.driver.gave <+: t.driver.gave) : OutcomesGiven cfg t := by
  have sameRead : ∀ key, t.readOf key = s.readOf key := fun key => by unfold readOf; rw [read]
  have sameKnown : ∀ key, t.knownOf cfg key = s.knownOf cfg key := fun key => by
    unfold knownOf
    obtain ⟨added, grew⟩ := logs key
    rw [sameRead, ← grew, List.take_append_of_le_length (within key)]
  intro i note held known
  have held' : s.notes[i]? = some note := by rw [← notes]; exact held
  have knownS : (s.knownOutcome cfg i).isSome = true := by
    unfold knownOutcome at known ⊢
    rw [held] at known
    rw [held']
    dsimp only at known ⊢
    rw [← sameKnown]
    exact known
  have place : t.noticePlace i = s.noticePlace i := by unfold noticePlace; rw [notes]
  rw [place]
  exact gave.subset (h i note held' knownS)

/-- A step from `s` to `t` within an invocation, for the outcomes given: what the run read grows
(`Steps`), and the run gave each outcome it knows after the step when it did before. -/
structure Gives (cfg : PipelineConfig) (s t : PipelineState) : Prop where
  steps : Steps cfg s t
  given : OutcomesGiven cfg s → OutcomesGiven cfg t

theorem Gives.trans {cfg : PipelineConfig} {s t u : PipelineState} (first : Gives cfg s t) (second : Gives cfg t u) :
    Gives cfg s u :=
  ⟨first.steps.trans second.steps, fun h => second.given (first.given h)⟩

theorem Gives.quiet {cfg : PipelineConfig} {s t : PipelineState} (within : ReadWithin cfg s) (kept : NotesKept cfg s t)
    (notes : t.notes = s.notes) (read : t.noticesRead = s.noticesRead) (gave : s.driver.gave <+: t.driver.gave) :
    Gives cfg s t :=
  ⟨Steps.quiet kept read within, fun h => h.quiet within kept.1 notes read gave⟩

theorem Gives.readNotices {cfg : PipelineConfig} {s : PipelineState} (within : ReadWithin cfg s) (key : Key) :
    Gives cfg s (s.readNotices cfg key) :=
  ⟨Steps.readNotices within key, fun _ => OutcomesGiven.readNotices s cfg key⟩

theorem Gives.place {cfg : PipelineConfig} {s : PipelineState} (within : ReadWithin cfg s) (ended : s.LogsEnded)
    (key : Key) (fails : Bool) : Gives cfg s (s.place cfg key fails) :=
  ⟨Steps.place within ended key fails, fun _ => by unfold PipelineState.place; exact OutcomesGiven.readNotices _ cfg key⟩

/-- The run's handling of an event of the queue gives items only after those given. -/
theorem handle_gave (cfg : PipelineConfig) (env : PipelineEnv) (u : PipelineState) (ended : u.LogsEnded)
    (e : QueueEvent) : u.driver.gave <+: (handle cfg env u e).driver.gave := by
  rcases handle_cases cfg env u ended e with ⟨_, _, _, _⟩ | ⟨y, key, fails, _, _, driver, _, _, _, is⟩
  · cases e with
    | finished result =>
      show u.driver.gave <+: (FlowDriverState.followUp u.replay u.driver (u.withCancel cfg (u.resultOf cfg env result))).gave
      exact (FlowDriverState.followUp_keeps u.replay u.driver _).gave
    | asked task number =>
      simp only [handle]
      unfold wakeAnswered
      split <;> exact List.prefix_refl _
    | start => simp only [handle]; split <;> (try split) <;> exact List.prefix_append _ _
    | ended => exact List.prefix_append _ _
    | deferred => exact List.prefix_append _ _
    | _ => exact List.prefix_refl _
  · rw [is]
    unfold PipelineState.place
    rw [readNotices_gave, ← driver]
    exact List.prefix_append _ _

theorem Gives.handle {cfg : PipelineConfig} (env : PipelineEnv) {u : PipelineState} (within : ReadWithin cfg u)
    (ended : u.LogsEnded) (e : QueueEvent) : Gives cfg u (handle cfg env u e) := by
  have kept := (NotesStep.handle (cfg := cfg) env ended e).1
  rcases handle_cases cfg env u ended e with ⟨read, notes, _, _⟩
    | ⟨y, key, fails, read, notes, driver, _, yEnded, logs, is⟩
  · exact Gives.quiet within kept notes read (handle_gave cfg env u ended e)
  · rw [is]
    have toY := Gives.quiet (t := y) within (NotesStep.grows notes logs).1 notes read (by rw [driver]; exact List.prefix_refl _)
    exact toY.trans (Gives.place toY.steps.within yEnded key fails)

theorem Gives.handleAll {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (u : PipelineState), ReadWithin cfg u → u.LogsEnded →
      Gives cfg u (events.foldl (PipelineState.handle cfg env) u) := by
  intro events
  induction events with
  | nil => intro u within _; exact Gives.quiet within (NotesKept.refl cfg u) rfl rfl (List.prefix_refl _)
  | cons e rest ih =>
    intro u within ended
    have first := Gives.handle env within ended e
    exact first.trans (ih _ first.steps.within (ended.handle cfg env e))

theorem Gives.withQueue {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (within : ReadWithin cfg s)
    (ended : s.LogsEnded) (q : QueueState) : Gives cfg s (s.withQueue cfg env q) := by
  have first := Gives.quiet (t := { s with queue := q }) within (NotesStep.same rfl rfl).1 rfl rfl (List.prefix_refl _)
  exact first.trans (Gives.handleAll env _ _ first.steps.within (ended.same rfl rfl))

theorem Gives.tellCancel {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (within : ReadWithin cfg s)
    (ended : s.LogsEnded) (key : Key) : Gives cfg s (s.tellCancel cfg env key) := by
  unfold PipelineState.tellCancel
  dsimp only
  have queued := Gives.withQueue env within ended (cancel (s.queueEnv cfg env) s.queue key).1
  split
  · have closed := Gives.quiet (cfg := cfg) queued.steps.within
      (NotesStep.withNotices (ended.withQueue cfg env _) key Notices.close Notices.close_grows).1 rfl rfl
      (List.prefix_refl _)
    exact (queued.trans closed).trans (Gives.readNotices closed.steps.within key)
  · exact queued

theorem Gives.cancelTask {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (within : ReadWithin cfg s)
    (ended : s.LogsEnded) (key : Key) (reason : String) : Gives cfg s (s.cancelTask cfg env key reason).1 :=
  cancelTask_induct (Gives cfg s ·) (Gives.quiet within (NotesKept.refl cfg s) rfl rfl (List.prefix_refl _)) fun c =>
    have first := Gives.quiet (t := { s with cancels := c }) within (NotesStep.same rfl rfl).1 rfl rfl (List.prefix_refl _)
    first.trans (Gives.tellCancel (s := { s with cancels := c }) env first.steps.within (ended.same rfl rfl) key)

theorem Gives.cancelOne {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (within : ReadWithin cfg s)
    (ended : s.LogsEnded) (key : Key) : Gives cfg s (s.cancelOne cfg env key) :=
  Gives.cancelTask env within ended key unawaitedReason

theorem Gives.cancelEach {cfg : PipelineConfig} (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), ReadWithin cfg s → s.LogsEnded →
      Gives cfg s (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s within _; exact Gives.quiet within (NotesKept.refl cfg s) rfl rfl (List.prefix_refl _)
  | cons key rest ih =>
    intro s within ended
    have first := Gives.cancelOne env within ended key
    exact first.trans (ih _ first.steps.within (ended.cancelOne cfg env key))

/-- A call of the driver that gives items only after those given, with what the run gives the queue
of it. -/
theorem Gives.drive {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (within : ReadWithin cfg s)
    (ended : s.LogsEnded) {driver : FlowDriverState} (gave : s.driver.gave <+: driver.gave) (made : List Task) :
    Gives cfg s (s.drive cfg env driver made) := by
  unfold PipelineState.drive
  dsimp only
  have first : Gives cfg s (s.withDriver cfg env driver) :=
    Gives.quiet within (NotesStep.same rfl rfl).1 rfl rfl gave
  refine first.trans ?_
  apply Gives.trans (Gives.withQueue env first.steps.within (ended.same rfl rfl) _)
  exact Gives.cancelEach env _ _ (Gives.withQueue env first.steps.within (ended.same rfl rfl) _).steps.within
    (LogsEnded.withQueue (s := s.withDriver cfg env driver) (ended.same rfl rfl) cfg env _)

theorem Gives.driveKeeps {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (within : ReadWithin cfg s)
    (ended : s.LogsEnded) {driver : FlowDriverState} (keeps : FlowDriverState.Keeps s.driver driver) (made : List Task) :
    Gives cfg s (s.drive cfg env driver made) :=
  Gives.drive env within ended keeps.gave made

theorem addSource_gave (d : FlowDriverState) (id : Nat) (source : ArrivalSource) : (d.addSource id source).gave = d.gave := by
  rcases FlowDriverState.addSource_cases d id source with eq | ⟨a, key, _, _, _, _, ⟨_, eq⟩ | ⟨_, eq⟩⟩ <;> rw [eq]
  · exact ((FlowDriverState.ownWaited_quiet _ _ key).trans (FlowDriverState.enqueue_quiet _ key)).sameGave
  · rfl

theorem arrivals_gave (d : FlowDriverState) (call : FlowCallPath) (oracle : List ArrivalItem)
    (marks : List (Option ArrivalMark)) (sources : List ArrivalSource) : (d.arrivals call oracle marks sources).1.gave = d.gave := by
  rcases FlowDriverState.arrivals_cases d call oracle marks sources with ⟨eq, _⟩ | ⟨found, _, eq⟩ <;> rw [eq]
  have each : ∀ (srcs : List ArrivalSource) (t : FlowDriverState),
      (srcs.foldl (fun t source => t.addSource d.arrivalsIds source) t).gave = t.gave := by
    intro srcs
    induction srcs with
    | nil => intro t; rfl
    | cons source rest ih => intro t; rw [List.foldl_cons, ih, addSource_gave]
  rw [each]
  rfl

theorem nextArrival_gave (d : FlowDriverState) (env : ArrivalsEnv) (call : FlowCallPath) (id : Nat) :
    (d.nextArrival env call id).1.gave = d.gave := by
  obtain ⟨_, _, _, _, eq⟩ := FlowDriverState.nextArrival_advanced d env call id
  rw [eq]

/-- In every state a run reaches, the run gave the flow code the outcome of each notice of the
invocation whose outcome it knows: it gives it in the step that lets it know it, the read of the
notices log (`readNotices`), which tells the driver (`FlowDriver._decided`); and no step lets it know an
outcome without that read. The driver gives an outcome only so, and so an `Arrivals` with the outcome
as a source takes it in the order the outcomes, the rows and the results were given. -/
theorem Reachable.outcomes_given {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) : OutcomesGiven cfg s := by
  have within := h.outcomeWaits.within
  induction h with
  | start => intro i note held; simp [initial] at held
  | @resume _ _ s env appending _ _ _ _ =>
    intro i note held
    have none : (s.resume cfg env appending).notes = [] := rfl
    rw [none] at held
    cases held
  | @called _ _ s env call decl unit asked after node reached made _ ih =>
    rw [taskCall_called made]
    have w := reached.outcomeWaits.within
    have graphed := Gives.quiet (cfg := cfg) (t := { s with graph := (s.graphCall call decl unit asked after).1, made := env.task :: s.made }) w
      (NotesStep.same rfl rfl).1 rfl rfl (List.prefix_refl _)
    exact (graphed.trans (Gives.driveKeeps env graphed.steps.within (reached.logsEnded.same rfl rfl)
      (FlowDriverState.add_quiet _ _ _ _).toKeeps _)).given (ih w)
  | @refused _ _ s env call decl unit asked after why reached refused ih =>
    rw [taskCall_refused refused]
    have w := reached.outcomeWaits.within
    exact (Gives.quiet (cfg := cfg) (t := { s with graph := (s.graphCall call decl unit asked after).1, made := env.task :: s.made }) w
      (NotesStep.same rfl rfl).1 rfl rfl (List.prefix_refl _)).given (ih w)
  | createTop env reached ih =>
    exact (Gives.driveKeeps env reached.outcomeWaits.within reached.logsEnded (FlowDriverState.create_quiet _ _).toKeeps
      _).given (ih reached.outcomeWaits.within)
  | create env up reached _ ih =>
    exact (Gives.driveKeeps env reached.outcomeWaits.within reached.logsEnded (FlowDriverState.create_quiet _ _).toKeeps
      _).given (ih reached.outcomeWaits.within)
  | wait env call key reached _ ih =>
    exact (Gives.driveKeeps env reached.outcomeWaits.within reached.logsEnded (FlowDriverState.wait_quiet _ _ _).toKeeps
      _).given (ih reached.outcomeWaits.within)
  | waited env call stop past reached ih =>
    exact (Gives.driveKeeps env reached.outcomeWaits.within reached.logsEnded
      (FlowDriverState.waited_quiet _ _ _ _).toKeeps _).given (ih reached.outcomeWaits.within)
  | give env reached ih =>
    exact (Gives.driveKeeps env reached.outcomeWaits.within reached.logsEnded (FlowDriverState.give_keeps _)
      _).given (ih reached.outcomeWaits.within)
  | cancelled env call reached ih =>
    exact (Gives.driveKeeps env reached.outcomeWaits.within reached.logsEnded
      (FlowDriverState.cancelled_quiet _ _).toKeeps _).given (ih reached.outcomeWaits.within)
  | ended env call how reached ih =>
    exact (Gives.driveKeeps env reached.outcomeWaits.within reached.logsEnded
      (FlowDriverState.ended_quiet _ _ _).toKeeps _).given (ih reached.outcomeWaits.within)
  | closeStuck env ready reached ih =>
    exact (Gives.driveKeeps env reached.outcomeWaits.within reached.logsEnded
      (FlowDriverState.stuck_quiet _ _).toKeeps _).given (ih reached.outcomeWaits.within)
  | endStuck env ready reached ih =>
    exact (Gives.driveKeeps env reached.outcomeWaits.within reached.logsEnded
      (FlowDriverState.endStuck_quiet _ _).toKeeps _).given (ih reached.outcomeWaits.within)
  | cancelRest env reached ih =>
    exact (Gives.driveKeeps env reached.outcomeWaits.within reached.logsEnded
      (FlowDriverState.cancelRest_quiet _).toKeeps _).given (ih reached.outcomeWaits.within)
  | closeRest env reached ih =>
    exact (Gives.driveKeeps env reached.outcomeWaits.within reached.logsEnded
      (FlowDriverState.closeRest_quiet _).toKeeps _).given (ih reached.outcomeWaits.within)
  | iterate env call key reached _ ih =>
    exact (Gives.driveKeeps env reached.outcomeWaits.within reached.logsEnded
      (FlowDriverState.iterate_quiet _ _ _).toKeeps _).given (ih reached.outcomeWaits.within)
  | nextRow env call id reached ih =>
    exact (Gives.driveKeeps env reached.outcomeWaits.within reached.logsEnded
      (FlowDriverState.nextRow_quiet _ _ _).toKeeps _).given (ih reached.outcomeWaits.within)
  | closeRows env id reached ih =>
    exact (Gives.driveKeeps env reached.outcomeWaits.within reached.logsEnded
      (FlowDriverState.closeRows_quiet _ _).toKeeps _).given (ih reached.outcomeWaits.within)
  | arrivals env call sources reached _ ih =>
    exact (Gives.drive env reached.outcomeWaits.within reached.logsEnded
      (by rw [arrivals_gave]; exact List.prefix_refl _) _).given (ih reached.outcomeWaits.within)
  | addSource env id source reached _ ih =>
    exact (Gives.drive env reached.outcomeWaits.within reached.logsEnded
      (by rw [addSource_gave]; exact List.prefix_refl _) _).given (ih reached.outcomeWaits.within)
  | nextArrival env call id reached ih =>
    exact (Gives.drive env reached.outcomeWaits.within reached.logsEnded
      (by rw [nextArrival_gave]; exact List.prefix_refl _) _).given (ih reached.outcomeWaits.within)
  | closeArrivals env id reached ih =>
    exact (Gives.driveKeeps env reached.outcomeWaits.within reached.logsEnded
      (FlowDriverState.closeArrivals_quiet _ _).toKeeps _).given (ih reached.outcomeWaits.within)
  | started env key reached _ ih =>
    exact (Gives.driveKeeps env reached.outcomeWaits.within reached.logsEnded
      (FlowDriverState.started_quiet _ _).toKeeps _).given (ih reached.outcomeWaits.within)
  | iterateAsks env call key reached _ ih =>
    exact (Gives.driveKeeps env reached.outcomeWaits.within reached.logsEnded
      (FlowDriverState.AsksOnly.quiet (FlowDriverState.iterateAsks_only _ _ _)).toKeeps _).given
      (ih reached.outcomeWaits.within)
  | nextAsk env call id reached ih =>
    exact (Gives.driveKeeps env reached.outcomeWaits.within reached.logsEnded
      (FlowDriverState.AsksOnly.quiet (FlowDriverState.nextAsk_only _ _ _)).toKeeps _).given
      (ih reached.outcomeWaits.within)
  | closeAsks env id reached ih =>
    exact (Gives.driveKeeps env reached.outcomeWaits.within reached.logsEnded
      (FlowDriverState.AsksOnly.quiet (FlowDriverState.closeAsks_only _ _)).toKeeps _).given
      (ih reached.outcomeWaits.within)
  | awaitOutcome env call i note reached _ _ ih =>
    exact (Gives.driveKeeps env reached.outcomeWaits.within reached.logsEnded
      (FlowDriverState.OutcomesOnly.quiet (FlowDriverState.awaitOutcome_only _ _ _ _ _)).toKeeps _).given
      (ih reached.outcomeWaits.within)
  | @deadline _ _ s env call seconds reached ih =>
    rcases deadline_cases cfg env s call seconds with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih reached.outcomeWaits.within
    · exact (Gives.driveKeeps env reached.outcomeWaits.within reached.logsEnded
        (FlowDriverState.deadline_quiet _ _ _ _).toKeeps _).given (ih reached.outcomeWaits.within)
  | clock env reached ih =>
    exact (Gives.driveKeeps env reached.outcomeWaits.within reached.logsEnded
      (FlowDriverState.due_keeps _ _ _) _).given (ih reached.outcomeWaits.within)
  | attach env reached ih =>
    exact (Gives.driveKeeps env reached.outcomeWaits.within reached.logsEnded
      (FlowDriverState.attach_quiet _).toKeeps _).given (ih reached.outcomeWaits.within)
  | dueRecorded env reached ih =>
    exact (Gives.driveKeeps env reached.outcomeWaits.within reached.logsEnded
      (FlowDriverState.due_keeps _ _ _) _).given (ih reached.outcomeWaits.within)
  | readNotices key reached ih => exact OutcomesGiven.readNotices _ cfg key
  | cancelTask env key reason reached _ ih =>
    exact (Gives.cancelTask env reached.outcomeWaits.within reached.logsEnded key reason).given
      (ih reached.outcomeWaits.within)
  | pass env reached ih =>
    exact (Gives.withQueue env reached.outcomeWaits.within reached.logsEnded _).given (ih reached.outcomeWaits.within)
  | done env _ _ _ reached _ _ _ _ _ _ ih =>
    exact (Gives.withQueue env reached.outcomeWaits.within reached.logsEnded _).given (ih reached.outcomeWaits.within)
  | giveUp env reached ih =>
    exact (Gives.withQueue env reached.outcomeWaits.within reached.logsEnded _).given (ih reached.outcomeWaits.within)
  | take key session point reached _ _ ih =>
    exact (Gives.quiet reached.outcomeWaits.within
      (NotesStep.withNotices reached.logsEnded key _ (Notices.take_grows session point)).1 rfl rfl
      (List.prefix_refl _)).given (ih reached.outcomeWaits.within)
  | ask key session reached _ _ ih =>
    exact (Gives.quiet reached.outcomeWaits.within
      (NotesStep.withNotices reached.logsEnded key _ (Notices.ask_grows session)).1 rfl rfl
      (List.prefix_refl _)).given (ih reached.outcomeWaits.within)
  | personNotice key text reached ih =>
    exact (Gives.quiet reached.outcomeWaits.within
      (NotesStep.withNotices reached.logsEnded key _ (Notices.send_grows _ _ _ _)).1 rfl rfl
      (List.prefix_refl _)).given (ih reached.outcomeWaits.within)
  | handAnswer key session life number reached _ _ ih =>
    exact (Gives.quiet reached.outcomeWaits.within
      (NotesStep.withNotices reached.logsEnded key _ (Notices.handAnswer_grows _ _ _)).1 rfl rfl
      (List.prefix_refl _)).given (ih reached.outcomeWaits.within)
  | emit key attempt session reached _ _ ih =>
    exact (Gives.quiet reached.outcomeWaits.within (NotesStep.withEmitted _ key _).1 rfl rfl
      (List.prefix_refl _)).given (ih reached.outcomeWaits.within)
  | question key attempt session same reached _ _ ih =>
    exact (Gives.quiet reached.outcomeWaits.within (NotesStep.withEmitted _ key _).1 rfl rfl
      (List.prefix_refl _)).given (ih reached.outcomeWaits.within)
  | reserve key need reached _ ih =>
    exact (Gives.quiet reached.outcomeWaits.within (NotesStep.reserve _ key need).1 rfl rfl
      (List.prefix_refl _)).given (ih reached.outcomeWaits.within)
  | @stop _ _ s reached ih =>
    exact (Gives.quiet (s := s) (t := s.stop) reached.outcomeWaits.within (NotesStep.same rfl rfl).1 rfl rfl
      (List.prefix_refl _)).given (ih reached.outcomeWaits.within)
  | settle key cost reached _ ih =>
    exact (Gives.quiet reached.outcomeWaits.within (NotesStep.settle _ key cost).1 rfl rfl
      (List.prefix_refl _)).given (ih reached.outcomeWaits.within)
  | @poll _ _ s key reached _ _ ih =>
    have quiet : s.driver.gave <+: (s.poll cfg key).driver.gave ∧ (s.poll cfg key).notes = s.notes
        ∧ (s.poll cfg key).noticesRead = s.noticesRead := by
      unfold PipelineState.poll
      split
      · exact ⟨List.prefix_refl _, rfl, rfl⟩
      · split
        · exact ⟨(FlowDriverState.emitted_quiet _ _).toKeeps.gave, rfl, rfl⟩
        · exact ⟨List.prefix_refl _, rfl, rfl⟩
    exact (Gives.quiet reached.outcomeWaits.within (NotesStep.poll s key).1 quiet.2.1 quiet.2.2 quiet.1).given
      (ih reached.outcomeWaits.within)
  | @pollAsk _ _ s key written reached _ _ ih =>
    have step := pollAsk_step cfg s key written
    exact (Gives.quiet reached.outcomeWaits.within (NotesStep.pollAsk reached.logsEnded key written).1
      (by rw [step.shape]) (by rw [step.shape])
      step.keeps.gave).given (ih reached.outcomeWaits.within)
  | @answer _ _ s key number text reached ih =>
    have step := answer_step cfg s key number text
    exact (Gives.quiet reached.outcomeWaits.within (NotesStep.answer reached.logsEnded key number text).1
      (by rw [step.shape]) (by rw [step.shape])
      step.keeps.gave).given (ih reached.outcomeWaits.within)
  | @closeAsked _ _ s env ready now lost reached ih =>
    have step := closeAsked_step cfg s env ready now lost
    exact (Gives.quiet reached.outcomeWaits.within (NotesStep.closeAsked reached.logsEnded env ready now lost).1
      (by rw [step.shape]) (by rw [step.shape])
      step.keeps.gave).given (ih reached.outcomeWaits.within)
  | @notify _ _ s key id text reached ih =>
    rcases notify_cases cfg s key id text with is | is <;> rw [is] <;> exact OutcomesGiven.readNotices _ cfg key

/-- The outcome of a notice that the run did not give is one the run does not know. -/
theorem Reachable.ungiven_unknown {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) {i : Nat} {note : FlowNotice} (held : s.notes[i]? = some note)
    (ungiven : outcomeItem note.key (s.noticePlace i) ∉ s.driver.gave) : s.knownOutcome cfg i = none := by
  cases known : s.knownOutcome cfg i with
  | none => rfl
  | some o =>
    exact absurd (h.outcomes_given i note held (by rw [known]; rfl)) ungiven


/-! ## An `Arrivals` that waits for an outcome waits for an open task -/

/-- What the sources of an `Arrivals` of `t` are: sources of an `Arrivals` of `s`, or ones of `new`. -/
def SourcesFrom (s t : FlowDriverState) (new : ArrivalSource → Prop) : Prop :=
  ∀ b ∈ t.arrivalsMade, ∀ src ∈ b.sources, (∃ a ∈ s.arrivalsMade, src ∈ a.sources) ∨ new src

theorem SourcesFrom.of_cores {s t : FlowDriverState} (new : ArrivalSource → Prop)
    (cores : t.arrivalsMade.map (·.core) = s.arrivalsMade.map (·.core)) : SourcesFrom s t new := by
  intro b mem src srcMem
  obtain ⟨a, held, same⟩ := FlowDriverState.core_mem cores mem
  obtain ⟨_, _, _, sources, _⟩ := FlowDriverState.core_eq same
  exact .inl ⟨a, held, by rw [sources]; exact srcMem⟩

theorem SourcesFrom.trans {s t u : FlowDriverState} {new : ArrivalSource → Prop} (first : SourcesFrom s t new)
    (cores : u.arrivalsMade.map (·.core) = t.arrivalsMade.map (·.core)) : SourcesFrom s u new := by
  intro b mem src srcMem
  rcases SourcesFrom.of_cores (fun _ => False) cores b mem src srcMem with ⟨a, held, inA⟩ | no
  · exact first a held src inA
  · exact no.elim

/-- A source flow code adds joins one `Arrivals`; the others keep theirs. -/
theorem addSource_from (d : FlowDriverState) (id : Nat) (source : ArrivalSource) :
    SourcesFrom d (d.addSource id source) (· = source) := by
  have joined : SourcesFrom d (d.setArrivals id fun b => { b with sources := b.sources ++ [source], waiting := false })
      (· = source) := by
    intro b mem src srcMem
    obtain ⟨b₀, held, is⟩ := List.mem_map.mp mem
    by_cases its : (b₀.id == id) = true
    · rw [ite_eq_left its] at is
      rw [← is] at srcMem
      rcases List.mem_append.mp srcMem with old | new
      · exact .inl ⟨b₀, held, old⟩
      · exact .inr (List.mem_singleton.mp new)
    · rw [ite_eq_right its] at is
      rw [← is] at srcMem
      exact .inl ⟨b₀, held, srcMem⟩
  rcases FlowDriverState.addSource_cases d id source with eq | ⟨a, key, _, _, _, _, ⟨_, eq⟩ | ⟨_, eq⟩⟩ <;> rw [eq]
  · exact SourcesFrom.of_cores _ rfl
  · exact joined.trans ((FlowDriverState.ownWaited_quiet _ _ key).trans (FlowDriverState.enqueue_quiet _ key)).cores
  · exact joined

/-- A new `Arrivals` has the sources flow code gives it. -/
theorem arrivals_from (d : FlowDriverState) (call : FlowCallPath) (oracle : List ArrivalItem)
    (marks : List (Option ArrivalMark)) (sources : List ArrivalSource) :
    SourcesFrom d (d.arrivals call oracle marks sources).1 (· ∈ sources) := by
  rcases FlowDriverState.arrivals_cases d call oracle marks sources with ⟨eq, _⟩ | ⟨found, _, eq⟩ <;> rw [eq]
  · exact SourcesFrom.of_cores _ rfl
  · have each : ∀ (rest : List ArrivalSource) (t : FlowDriverState), SourcesFrom d t (· ∈ sources) →
        (∀ src ∈ rest, src ∈ sources) →
        SourcesFrom d (rest.foldl (fun t source => t.addSource d.arrivalsIds source) t) (· ∈ sources) := by
      intro rest
      induction rest with
      | nil => intro t h _; exact h
      | cons source more ih =>
        intro t h inSources
        refine ih _ (fun b mem src srcMem => ?_) fun src mem => inSources src (List.mem_cons_of_mem _ mem)
        rcases addSource_from t d.arrivalsIds source b mem src srcMem with ⟨a, held, inA⟩ | same
        · exact h a held src inA
        · exact .inr (same ▸ inSources source List.mem_cons_self)
    refine each sources _ (fun b mem src srcMem => ?_) fun _ mem => mem
    rcases List.mem_append.mp mem with old | new
    · exact .inl ⟨b, old, srcMem⟩
    · simp only [List.mem_singleton] at new
      rw [new] at srcMem
      cases srcMem

/-- Each outcome an `Arrivals` has as a source names a notice flow code sent in the invocation, of a
key of a task the graph holds (`Sourced`). -/
def OutcomesSourced (s : PipelineState) : Prop :=
  ∀ a ∈ s.driver.arrivalsMade, ∀ key place, ArrivalSource.outcome key place ∈ a.sources →
    s.Sourced (.outcome key place)

/-- The notices flow code sent a task stay, in a step that keeps `notes`. -/
theorem notesTo_kept {cfg : PipelineConfig} {s t : PipelineState} (kept : NotesKept cfg s t) (key : Key) :
    (s.notesTo key).length ≤ (t.notesTo key).length := by
  have prefixKeys : ∀ (l m : List FlowNotice), (∀ (i : Nat) (note : FlowNotice), l[i]? = some note →
      ∃ k : FlowNotice, m[i]? = some k ∧ k.key = note.key) → (l.filter (·.key == key)).length ≤ (m.filter (·.key == key)).length := by
    intro l
    induction l with
    | nil => intro _ _; simp
    | cons x xs ih =>
      intro m same
      cases m with
      | nil => obtain ⟨_, none, _⟩ := same 0 x rfl; cases none
      | cons y ys =>
        obtain ⟨k, at0, keyIs⟩ := same 0 x rfl
        simp only [List.getElem?_cons_zero, Option.some.injEq] at at0
        subst at0
        have rest := ih ys fun i note held => same (i + 1) note held
        simp only [List.filter_cons, keyIs]
        split <;> simp [rest]
  exact prefixKeys _ _ fun i note held => by
    obtain ⟨k, at_, keyIs, _⟩ := kept.2 i note held
    exact ⟨k, at_, keyIs⟩

/-- A step that keeps `notes` and the graph's tasks, and of whose `Arrivals` each source is one an
`Arrivals` had or one of `new`, sourced, keeps the outcome sources sourced. -/
theorem OutcomesSourced.kept {cfg : PipelineConfig} {s t : PipelineState} (h : OutcomesSourced s)
    {new : ArrivalSource → Prop} (sources : SourcesFrom s.driver t.driver new) (fresh : ∀ src, new src → s.Sourced src)
    (kept : NotesKept cfg s t) (graph : ∀ key ∈ s.graph.nodes.map (·.key), key ∈ t.graph.nodes.map (·.key)) :
    OutcomesSourced t := by
  intro b mem key place source
  have held : s.Sourced (.outcome key place) := by
    rcases sources b mem _ source with ⟨a, aHeld, inA⟩ | isNew
    · exact h a aHeld key place inA
    · exact fresh _ isNew
  exact ⟨graph key held.1, Nat.lt_of_lt_of_le held.2 (notesTo_kept kept key)⟩

/-- A call of the driver, with what the run gives the queue of it, keeps the outcome sources sourced
when the call adds only sourced ones. -/
theorem OutcomesSourced.drive {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (h : OutcomesSourced s)
    (within : ReadWithin cfg s) (ended : s.LogsEnded) {driver : FlowDriverState} (gave : s.driver.gave <+: driver.gave)
    {new : ArrivalSource → Prop} (sources : SourcesFrom s.driver driver new) (fresh : ∀ src, new src → s.Sourced src)
    (made : List Task) : OutcomesSourced (s.drive cfg env driver made) :=
  h.kept (sources.trans (drive_arrivals cfg env s driver made).made) fresh
    (Gives.drive env within ended gave made).steps.kept (by rw [drive_graph]; exact fun _ held => held)

theorem OutcomesSourced.driveKeeps {cfg : PipelineConfig} (env : PipelineEnv) {s : PipelineState} (h : OutcomesSourced s)
    (within : ReadWithin cfg s) (ended : s.LogsEnded) {driver : FlowDriverState} (keeps : FlowDriverState.Keeps s.driver driver)
    (made : List Task) : OutcomesSourced (s.drive cfg env driver made) :=
  h.drive env within ended keeps.gave (SourcesFrom.of_cores (fun _ => False) keeps.cores) (fun _ no => no.elim) made

/-- A step that changes the `Arrivals` in no source, keeps `notes` and the graph's tasks. -/
theorem OutcomesSourced.frame {cfg : PipelineConfig} {s t : PipelineState} (h : OutcomesSourced s)
    (frame : ArrivalsFrame s t) (kept : NotesKept cfg s t)
    (graph : ∀ key ∈ s.graph.nodes.map (·.key), key ∈ t.graph.nodes.map (·.key)) : OutcomesSourced t :=
  h.kept (SourcesFrom.of_cores (fun _ => False) frame.made) (fun _ no => no.elim) kept graph

/-- In every state a run reaches, each outcome an `Arrivals` has as a source names a notice flow code
sent in the invocation, of a key of a task the graph holds: flow code adds the outcome of a notice
through the handle `Pending.notify` returned, and the notices of the invocation and the graph's tasks
only grow. -/
theorem Reachable.outcomesSourced {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) : OutcomesSourced s := by
  induction h with
  | start => intro a mem; cases mem
  | @resume _ _ s env appending _ _ _ _ => intro a mem; cases mem
  | @called _ _ s env call decl unit asked after node reached made _ ih =>
    rw [taskCall_called made]
    have w := reached.outcomeWaits.within
    have graphed : OutcomesSourced
        { s with graph := (s.graphCall call decl unit asked after).1, made := env.task :: s.made } :=
      ih.kept (SourcesFrom.of_cores (fun _ => False) rfl) (fun _ no => no.elim) (NotesKept.refl cfg s)
        (graphCall_keeps s call decl unit asked after)
    exact graphed.driveKeeps env w (reached.logsEnded.same rfl rfl) (FlowDriverState.add_quiet _ _ _ _).toKeeps _
  | @refused _ _ s env call decl unit asked after why reached refused ih =>
    rw [taskCall_refused refused]
    exact ih.kept (SourcesFrom.of_cores (fun _ => False) rfl) (fun _ no => no.elim) (NotesKept.refl cfg s)
      (graphCall_keeps s call decl unit asked after)
  | createTop env reached ih =>
    exact ih.driveKeeps env reached.outcomeWaits.within reached.logsEnded (FlowDriverState.create_quiet _ _).toKeeps _
  | create env up reached _ ih =>
    exact ih.driveKeeps env reached.outcomeWaits.within reached.logsEnded (FlowDriverState.create_quiet _ _).toKeeps _
  | wait env call key reached _ ih =>
    exact ih.driveKeeps env reached.outcomeWaits.within reached.logsEnded (FlowDriverState.wait_quiet _ _ _).toKeeps _
  | waited env call stop past reached ih =>
    exact ih.driveKeeps env reached.outcomeWaits.within reached.logsEnded (FlowDriverState.waited_quiet _ _ _ _).toKeeps _
  | give env reached ih =>
    exact ih.driveKeeps env reached.outcomeWaits.within reached.logsEnded (FlowDriverState.give_keeps _) _
  | cancelled env call reached ih =>
    exact ih.driveKeeps env reached.outcomeWaits.within reached.logsEnded (FlowDriverState.cancelled_quiet _ _).toKeeps _
  | ended env call how reached ih =>
    exact ih.driveKeeps env reached.outcomeWaits.within reached.logsEnded (FlowDriverState.ended_quiet _ _ _).toKeeps _
  | closeStuck env ready reached ih =>
    exact ih.driveKeeps env reached.outcomeWaits.within reached.logsEnded (FlowDriverState.stuck_quiet _ _).toKeeps _
  | endStuck env ready reached ih =>
    exact ih.driveKeeps env reached.outcomeWaits.within reached.logsEnded (FlowDriverState.endStuck_quiet _ _).toKeeps _
  | cancelRest env reached ih =>
    exact ih.driveKeeps env reached.outcomeWaits.within reached.logsEnded (FlowDriverState.cancelRest_quiet _).toKeeps _
  | closeRest env reached ih =>
    exact ih.driveKeeps env reached.outcomeWaits.within reached.logsEnded (FlowDriverState.closeRest_quiet _).toKeeps _
  | iterate env call key reached _ ih =>
    exact ih.driveKeeps env reached.outcomeWaits.within reached.logsEnded (FlowDriverState.iterate_quiet _ _ _).toKeeps _
  | nextRow env call id reached ih =>
    exact ih.driveKeeps env reached.outcomeWaits.within reached.logsEnded (FlowDriverState.nextRow_quiet _ _ _).toKeeps _
  | closeRows env id reached ih =>
    exact ih.driveKeeps env reached.outcomeWaits.within reached.logsEnded (FlowDriverState.closeRows_quiet _ _).toKeeps _
  | arrivals env call sources reached holds ih =>
    exact ih.drive env reached.outcomeWaits.within reached.logsEnded (by rw [arrivals_gave]; exact List.prefix_refl _)
      (arrivals_from _ _ _ _ _) (fun src mem => holds src mem) _
  | addSource env id source reached holds ih =>
    exact ih.drive env reached.outcomeWaits.within reached.logsEnded (by rw [addSource_gave]; exact List.prefix_refl _)
      (addSource_from _ _ _) (fun src same => same ▸ holds) _
  | @nextArrival _ _ s env call id reached ih =>
    obtain ⟨g, keeps, madeIs⟩ := FlowDriverState.nextArrival_made s.driver (s.arrivalsEnv cfg) call id
    refine ih.drive env reached.outcomeWaits.within reached.logsEnded
      (by rw [nextArrival_gave]; exact List.prefix_refl _) (new := fun _ => False) (fun b mem src srcMem => ?_)
      (fun _ no => no.elim) _
    rw [madeIs] at mem
    obtain ⟨b₀, held, rfl⟩ := List.mem_map.mp mem
    rw [(keeps b₀).1] at srcMem
    exact .inl ⟨b₀, held, srcMem⟩
  | closeArrivals env id reached ih =>
    exact ih.driveKeeps env reached.outcomeWaits.within reached.logsEnded (FlowDriverState.closeArrivals_quiet _ _).toKeeps _
  | started env key reached _ ih =>
    exact ih.driveKeeps env reached.outcomeWaits.within reached.logsEnded (FlowDriverState.started_quiet _ _).toKeeps _
  | iterateAsks env call key reached _ ih =>
    exact ih.driveKeeps env reached.outcomeWaits.within reached.logsEnded
      (FlowDriverState.AsksOnly.quiet (FlowDriverState.iterateAsks_only _ _ _)).toKeeps _
  | nextAsk env call id reached ih =>
    exact ih.driveKeeps env reached.outcomeWaits.within reached.logsEnded
      (FlowDriverState.AsksOnly.quiet (FlowDriverState.nextAsk_only _ _ _)).toKeeps _
  | closeAsks env id reached ih =>
    exact ih.driveKeeps env reached.outcomeWaits.within reached.logsEnded
      (FlowDriverState.AsksOnly.quiet (FlowDriverState.closeAsks_only _ _)).toKeeps _
  | awaitOutcome env call i note reached _ _ ih =>
    exact ih.driveKeeps env reached.outcomeWaits.within reached.logsEnded
      (FlowDriverState.OutcomesOnly.quiet (FlowDriverState.awaitOutcome_only _ _ _ _ _)).toKeeps _
  | @deadline _ _ s env call seconds reached ih =>
    rcases deadline_cases cfg env s call seconds with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact ih.driveKeeps env reached.outcomeWaits.within reached.logsEnded
        (FlowDriverState.deadline_quiet _ _ _ _).toKeeps _
  | clock env reached ih =>
    exact ih.driveKeeps env reached.outcomeWaits.within reached.logsEnded (FlowDriverState.due_keeps _ _ _) _
  | attach env reached ih =>
    exact ih.driveKeeps env reached.outcomeWaits.within reached.logsEnded (FlowDriverState.attach_quiet _).toKeeps _
  | dueRecorded env reached ih =>
    exact ih.driveKeeps env reached.outcomeWaits.within reached.logsEnded (FlowDriverState.due_keeps _ _ _) _
  | readNotices key reached ih =>
    exact ih.frame (readNotices_arrivals _ cfg key) (Steps.readNotices reached.outcomeWaits.within key).kept
      (fun _ held => held)
  | cancelTask env key reason reached _ ih =>
    exact ih.frame (cancelTask_arrivals cfg env _ key reason)
      (Moves.cancelTask env reached.outcomeWaits.within reached.logsEnded key reason).steps.kept
      (fun _ held => by rw [cancelTask_graph]; exact held)
  | pass env reached ih =>
    exact ih.frame (withQueue_arrivals cfg env _ _) (Gives.withQueue env reached.outcomeWaits.within reached.logsEnded _).steps.kept
      (by rw [withQueue_graph]; exact fun _ held => held)
  | done env _ _ _ reached _ _ _ _ _ _ ih =>
    exact ih.frame (withQueue_arrivals cfg env _ _) (Gives.withQueue env reached.outcomeWaits.within reached.logsEnded _).steps.kept
      (by rw [withQueue_graph]; exact fun _ held => held)
  | giveUp env reached ih =>
    exact ih.frame (withQueue_arrivals cfg env _ _) (Gives.withQueue env reached.outcomeWaits.within reached.logsEnded _).steps.kept
      (by rw [withQueue_graph]; exact fun _ held => held)
  | take key session point reached _ _ ih =>
    exact ih.frame ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
      (NotesStep.withNotices reached.logsEnded key _ (Notices.take_grows session point)).1 (fun _ held => held)
  | ask key session reached _ _ ih =>
    exact ih.frame ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
      (NotesStep.withNotices reached.logsEnded key _ (Notices.ask_grows session)).1 (fun _ held => held)
  | personNotice key text reached ih =>
    exact ih.frame ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
      (NotesStep.withNotices reached.logsEnded key _ (Notices.send_grows _ _ _ _)).1 (fun _ held => held)
  | handAnswer key session life number reached _ _ ih =>
    exact ih.frame ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
      (NotesStep.withNotices reached.logsEnded key _ (Notices.handAnswer_grows _ _ _)).1 (fun _ held => held)
  | emit key attempt session reached _ _ ih =>
    exact ih.frame ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩ (NotesStep.withEmitted _ key _).1 (fun _ held => held)
  | question key attempt session same reached _ _ ih =>
    exact ih.frame ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩ (NotesStep.withEmitted _ key _).1 (fun _ held => held)
  | reserve key need reached _ ih =>
    exact ih.frame ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩ (NotesStep.reserve _ key need).1 (fun _ held => held)
  | @stop _ _ s reached ih =>
    exact ih.frame (⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩ : ArrivalsFrame s s.stop)
      (NotesStep.same (cfg := cfg) (s := s) (t := s.stop) rfl rfl).1 (fun _ held => held)
  | settle key cost reached _ ih =>
    exact ih.frame ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩ (NotesStep.settle _ key cost).1 (fun _ held => held)
  | @poll _ _ s key reached _ _ ih =>
    have made : (s.poll cfg key).driver.arrivalsMade = s.driver.arrivalsMade ∧ (s.poll cfg key).graph = s.graph := by
      unfold PipelineState.poll
      split
      · exact ⟨rfl, rfl⟩
      · split
        · exact ⟨by unfold FlowDriverState.emitted; split <;> rfl, rfl⟩
        · exact ⟨rfl, rfl⟩
    exact ih.kept (SourcesFrom.of_cores (fun _ => False) (by rw [made.1])) (fun _ no => no.elim)
      (NotesStep.poll s key).1 (by rw [made.2]; exact fun _ held => held)
  | @pollAsk _ _ s key written reached _ _ ih =>
    have step := pollAsk_step cfg s key written
    exact ih.kept (SourcesFrom.of_cores (fun _ => False) step.keeps.cores) (fun _ no => no.elim)
      (NotesStep.pollAsk reached.logsEnded key written).1 (by rw [step.shape]; exact fun _ held => held)
  | @answer _ _ s key number text reached ih =>
    have step := answer_step cfg s key number text
    exact ih.kept (SourcesFrom.of_cores (fun _ => False) step.keeps.cores) (fun _ no => no.elim)
      (NotesStep.answer reached.logsEnded key number text).1 (by rw [step.shape]; exact fun _ held => held)
  | @closeAsked _ _ s env ready now lost reached ih =>
    have step := closeAsked_step cfg s env ready now lost
    exact ih.kept (SourcesFrom.of_cores (fun _ => False) step.keeps.cores) (fun _ no => no.elim)
      (NotesStep.closeAsked reached.logsEnded env ready now lost).1 (by rw [step.shape]; exact fun _ held => held)
  | @notify _ _ s key id text reached ih =>
    have kept := (NotesStep.notify (cfg := cfg) reached.logsEnded key id text).1
    rcases notify_cases cfg s key id text with is | is <;> rw [is] at kept ⊢ <;>
      (refine ih.frame (ArrivalsFrame.readNotices ?_ cfg key) kept (fun _ held => held)
       exact ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩)

/-- The `place`-th notice flow code sent the task of `key` in the invocation is the notice of a
handle whose place it is. -/
theorem notesTo_handle {notes : List FlowNotice} {key : Key} {place : Nat} {note : FlowNotice}
    (at_ : (notes.filter (·.key == key))[place]? = some note) :
    ∃ i, notes[i]? = some note ∧ note.key = key ∧ (notes.take i).countP (·.key == note.key) = place := by
  induction notes generalizing place with
  | nil => simp at at_
  | cons x xs ih =>
    by_cases its : (x.key == key) = true
    · simp only [List.filter_cons, its, ↓reduceIte] at at_
      cases place with
      | zero =>
        simp only [List.getElem?_cons_zero, Option.some.injEq] at at_
        subst at_
        exact ⟨0, rfl, by simpa using its, by simp⟩
      | succ p =>
        simp only [List.getElem?_cons_succ] at at_
        obtain ⟨i, held, keyIs, count⟩ := ih at_
        refine ⟨i + 1, by simpa using held, keyIs, ?_⟩
        rw [List.take_succ_cons, List.countP_cons, count]
        simp [keyIs, beq_iff_eq.mp its]
    · simp only [List.filter_cons, its, Bool.false_eq_true, ↓reduceIte] at at_
      obtain ⟨i, held, keyIs, count⟩ := ih at_
      refine ⟨i + 1, by simpa using held, keyIs, ?_⟩
      rw [List.take_succ_cons, List.countP_cons, count]
      have differ : (x.key == note.key) = false := by
        rw [keyIs]; simpa using its
      simp [differ]

/-- The task of a notice whose outcome the run does not know, of a key the graph holds, is open in
the driver, its result still to come: its end or its deferral decides the outcome
(`Reachable.ended_known`), and its result comes after it. -/
theorem Reachable.unknown_open {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) {i : Nat} {note : FlowNotice}
    (held : s.notes[i]? = some note) (graphed : note.key ∈ s.graph.nodes.map (·.key))
    (unknown : s.knownOutcome cfg i = none) : note.key ∈ s.driver.«open» := by
  have wired := h.wired apart
  have parts := h.components
  obtain ⟨node, inGraph, its⟩ := List.mem_map.mp graphed
  have queuedKey : note.key ∈ s.driver.queuedKeys := by
    rw [← its]
    exact wired.held node inGraph
  refine FlowDriverState.open_of_queued parts.driver.keys (.inl queuedKey) ?_
  cases done : s.driver.isDone note.key with
  | false => rfl
  | true =>
    exfalso
    obtain ⟨result, heldResult, same⟩ := List.any_eq_true.mp done
    have given := parts.driver.done_given result heldResult
    rw [show result.key = note.key by simpa using same] at given
    have resulted : note.key ∈ s.driver.resultKeys := by
      unfold FlowDriverState.resultKeys
      exact List.mem_append_left _ (List.mem_append_left _ given)
    obtain ⟨r, told, own, rkey⟩ := mem_finishedKeys.mp (wired.results.subset resulted)
    have endedKey : s.endedKey note.key = true := by
      rw [endedKey_iff]
      rcases parts.queue.finished_told told own with ⟨a, endedAt⟩ | ⟨c, deferredAt⟩
      · exact .inl ⟨r, a, endedAt, rkey⟩
      · exact .inr ⟨r.task, c, deferredAt, rkey⟩
    obtain ⟨o, known⟩ := h.ended_known apart endedKey held rfl
    rw [known] at unknown
    cases unknown

/-- When the driver closes the flow calls that nothing will answer (`closeStuck`), in a state a run
reaches where the ids `uuid4` made in the current invocation do not collide, no `Arrivals` waits, and
none of a flow call it closed waits after it, the outcome sources too: an `Arrivals` that waits for an
outcome the run did not give waits for a notice whose outcome the run does not know
(`Reachable.outcomes_given`), whose task is open (`Reachable.unknown_open`), and the driver closes only
when no key is open (`FlowDriverState.Reachable.stuck_arrivals`). -/
theorem Reachable.closeStuck_arrivals {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) {ready : Bool}
    (closes : (s.driver.closeStuck ready).2 = true) :
    (∀ a ∈ s.driver.arrivalsMade, a.waiting = false)
      ∧ ∀ a ∈ (s.driver.closeStuck ready).1.arrivalsMade, a.waiting = false := by
  refine h.components.driver.stuck_arrivals (fun a mem key place source ungiven => ?_) ready closes
  obtain ⟨graphed, lt⟩ := h.outcomesSourced a mem key place source
  obtain ⟨note, at_⟩ : ∃ note, (s.notesTo key)[place]? = some note :=
    ⟨_, List.getElem?_eq_getElem lt⟩
  obtain ⟨i, held, keyIs, count⟩ := notesTo_handle at_
  have placeIs : s.noticePlace i = place := by
    unfold noticePlace
    rw [held]
    exact count
  have unknown := h.ungiven_unknown held (by rw [keyIs, placeIs]; exact ungiven)
  have opened := h.unknown_open apart held (by rw [keyIs]; exact graphed) unknown
  rw [keyIs] at opened
  exact opened

/-! ## The outcome of a refused notice follows the record -/

/-- The `place`-th notice flow code sent the task of `key` in the invocation is marked with its
ticket, once it has one: its number in the task's notices log, or its refusal. -/
theorem noticeMark_ticket {s : PipelineState} {key : Key} {place : Nat} {note : FlowNotice}
    (at_ : (s.notesTo key)[place]? = some note) : s.noticeMark key place = note.ticket.map .notice := by
  unfold noticeMark
  rw [at_]
  rfl

/-- The notice the mark of an outcome names by a refusal is one flow code sent the task of `key` in the
invocation, as the `place`-th, which got that refusal as it was sent: the run knows its outcome as that
refusal (`knownOutcome`), which flow code reads (`SentNotice.outcome`). -/
theorem noticeMark_refused {cfg : PipelineConfig} {s : PipelineState} {key : Key} {place : Nat}
    {r : NoticeRefusal} (marked : s.noticeMark key place = some (.notice (.error r))) :
    ∃ i note, s.notes[i]? = some note ∧ note.key = key ∧ s.noticePlace i = place
      ∧ note.ticket = some (.error r) ∧ s.knownOutcome cfg i = some (.refused r) := by
  cases at_ : (s.notesTo key)[place]? with
  | none =>
    unfold noticeMark at marked
    rw [at_] at marked
    cases marked
  | some note =>
    rw [noticeMark_ticket at_] at marked
    have refused : note.ticket = some (.error r) := by
      cases ticketed : note.ticket with
      | none => rw [ticketed] at marked; cases marked
      | some t =>
        rw [ticketed] at marked
        simp only [Option.map_some, Option.some.injEq, ArrivalMark.notice.injEq] at marked
        rw [marked]
    obtain ⟨i, held, keyIs, count⟩ := notesTo_handle at_
    refine ⟨i, note, held, keyIs, by unfold noticePlace; rw [held]; exact count, refused, ?_⟩
    unfold knownOutcome
    rw [held]
    simp [refused, Notices.outcome]

/-- An `Arrivals` that follows its record takes the outcome of a refused notice from it, at once. Of an
`Arrivals` that follows its record, where the record names the outcome of the `place`-th notice flow
code sent the task of `key` at its place and marks it with the refusal `r`, when the flow code had
added that outcome as a source by then (`offers`, flow code's determinism) and the notice it sent as
the `place`-th got the refusal `r` as it was sent: the run knows that outcome once the notice got
its refusal, so it gave it (`Reachable.outcomes_given`), and when the flow code asks the `Arrivals` for its next
item, it gives that outcome and still follows its record. A refused notice so keeps the record's
order as a result of a task the resume skipped does. -/
theorem Reachable.arrivals_take_refused {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s)
    {a : Arrivals} (mem : a ∈ s.driver.arrivalsMade) (opened : a.state = .«open») (follows : a.follows = true)
    {key : Key} {place : Nat} (at_ : a.oracle[a.taken.length]? = some (outcomeItem key place))
    (sourced : s.driver.offers a (outcomeItem key place) = true)
    {r : NoticeRefusal} (marked : a.markAt = some (.notice (.error r)))
    {note : FlowNotice} (sent : (s.notesTo key)[place]? = some note) (refused : note.ticket = some (.error r)) :
    (s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).2 = .item (outcomeItem key place)
      ∧ (s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).1.arrivalsOf a.id
        = some { a with taken := a.taken ++ [outcomeItem key place], follows := true, waiting := false } := by
  have now : s.noticeMark key place = some (.notice (.error r)) := by
    rw [noticeMark_ticket sent, refused]
    rfl
  obtain ⟨i, held, inNotes, keyIs, placeIs, _, known⟩ := noticeMark_refused (cfg := cfg) now
  have given : outcomeItem key place ∈ s.driver.gave := by
    have := h.outcomes_given i held inNotes (by rw [known]; rfl)
    rwa [keyIs, placeIs] at this
  rcases (h.arrivals_take_outcome mem opened follows at_ sourced).2 with ⟨gives, after, _⟩ | ⟨_, _, ungiven⟩ | ⟨_, _, other⟩
  · exact ⟨gives, after⟩
  · exact absurd given ungiven
  · exact absurd ⟨by rw [marked]; rfl, by rw [now, marked]⟩ other

/-- Across invocations, a refused notice gives the flow code the refusal it gave before. Take a read of
an `Arrivals` in an earlier invocation (`s₀`) that had the run write the row `R` of the outcome of the
`place`-th notice flow code sent the task of `key`, marked with the refusal `r`, and the record of the
current invocation, whose mark at the place of an `Arrivals` of the same flow call and number is that
of `R`. When that `Arrivals` gives the outcome from its record and still follows it, the notice flow
code sent as the `place`-th in each invocation got the refusal `r` as it was sent, and the run knows its
outcome as that refusal in both (`knownOutcome`): the flow code reads what it read before. -/
theorem Reachable.refusal_read_before {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s)
    {a : Arrivals} (mem : a ∈ s.driver.arrivalsMade) (opened : a.state = .«open») (follows : a.follows = true)
    {key : Key} {place : Nat} (at_ : a.oracle[a.taken.length]? = some (outcomeItem key place))
    (sourced : s.driver.offers a (outcomeItem key place) = true)
    (gives : (s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).2 = .item (outcomeItem key place))
    (still : ∀ b, (s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).1.arrivalsOf a.id = some b → b.follows = true)
    {began₀ : PipelineState} {ids₀ : List Task} {s₀ : PipelineState} (h₀ : Reachable cfg began₀ ids₀ s₀)
    (env₀ : PipelineEnv) (call₀ : FlowCallPath) (id₀ : Nat) {R : ArrivalRow}
    (written : R ∈ ((s₀.drive cfg env₀ (s₀.driver.nextArrival (s₀.arrivalsEnv cfg) call₀ id₀).1).arrivals.rows
        cfg.arrivalsFormat).drop (s₀.arrivals.rows cfg.arrivalsFormat).length)
    (sameItem : R.item = outcomeItem key place)
    (placed : (marksOf (began.arrivals.rows cfg.arrivalsFormat) a.call.id a.number)[a.taken.length]? = some R.mark)
    {r : NoticeRefusal} (refusal : R.mark = some (.notice (.error r))) :
    (∃ i note, s₀.notes[i]? = some note ∧ note.key = key ∧ s₀.noticePlace i = place
      ∧ note.ticket = some (.error r) ∧ s₀.knownOutcome cfg i = some (.refused r))
    ∧ (∃ i note, s.notes[i]? = some note ∧ note.key = key ∧ s.noticePlace i = place
      ∧ note.ticket = some (.error r) ∧ s.knownOutcome cfg i = some (.refused r)) := by
  obtain ⟨t, before, now⟩ := h.outcome_read_before mem opened follows at_ sourced gives still h₀ env₀ call₀ id₀
    written sameItem placed
  have named : s₀.noticeMark key place = R.mark := by
    have := h₀.arrivals_marked env₀ call₀ id₀ R written
    rw [sameItem] at this
    exact this.symm
  have isT : t = .error r := by
    rw [named, refusal] at before
    simp only [Option.some.injEq, ArrivalMark.notice.injEq] at before
    exact before.symm
  rw [isT] at now
  exact ⟨noticeMark_refused (by rw [named, refusal]), noticeMark_refused now⟩

end PipelineState

/-- info: 'Contraagent.PipelineState.Reachable.record_taken' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.record_taken

/-- info: 'Contraagent.PipelineState.Invocations.arrivals_take_record' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Invocations.arrivals_take_record

/-- info: 'Contraagent.PipelineState.Invocations.arrivals_same_attempt' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Invocations.arrivals_same_attempt

/-- info: 'Contraagent.PipelineState.Reachable.arrivals_marked' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.arrivals_marked

/-- info: 'Contraagent.PipelineState.Invocations.arrivals_read_before' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Invocations.arrivals_read_before

/-- info: 'Contraagent.PipelineState.Reachable.record_lost' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.record_lost

/-- info: 'Contraagent.PipelineState.Reachable.arrivals_woken' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.arrivals_woken

/-- info: 'Contraagent.PipelineState.Reachable.arrivals_take_outcome' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.arrivals_take_outcome

/-- info: 'Contraagent.PipelineState.Reachable.outcome_read_before' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.outcome_read_before

/-- info: 'Contraagent.PipelineState.Reachable.outcomes_given' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.outcomes_given

/-- info: 'Contraagent.PipelineState.Reachable.closeStuck_arrivals' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.closeStuck_arrivals

/-- info: 'Contraagent.PipelineState.Reachable.arrivals_take_refused' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.arrivals_take_refused

/-- info: 'Contraagent.PipelineState.Reachable.refusal_read_before' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.refusal_read_before

end Contraagent
