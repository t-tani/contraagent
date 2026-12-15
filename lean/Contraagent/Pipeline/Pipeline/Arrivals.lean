import Contraagent.Pipeline.Pipeline.Reuse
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
invocation that follows its record, where the record names an item at its place. When the item is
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
joins the two: while a resume follows the record, the flow code reads what it read before.
-/

namespace Contraagent

namespace PipelineState

/-! ## What leaves the arrivals log as it was -/

/-- `t` holds the arrivals log of `s`, the rows it read as the invocation began, the rows the
driver recorded, its `Arrivals`, the `Arrivals` a row of which the run could not write, the keys
the driver holds as started, and each key's place in the journal as the invocation began. -/
structure ArrivalsFrame (s t : PipelineState) : Prop where
  arrivals : t.arrivals = s.arrivals
  records : t.records = s.records
  rows : t.driver.arrivalRows = s.driver.arrivalRows
  made : t.driver.arrivalsMade = s.driver.arrivalsMade
  lost : t.arrivalsLost = s.arrivalsLost
  startedKeys : t.driver.startedKeys = s.driver.startedKeys
  replay : t.replay = s.replay

theorem ArrivalsFrame.refl (s : PipelineState) : ArrivalsFrame s s := ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩

theorem ArrivalsFrame.trans {s t u : PipelineState} (first : ArrivalsFrame s t) (second : ArrivalsFrame t u) :
    ArrivalsFrame s u :=
  ⟨second.arrivals.trans first.arrivals, second.records.trans first.records, second.rows.trans first.rows,
    second.made.trans first.made, second.lost.trans first.lost, second.startedKeys.trans first.startedKeys,
    second.replay.trans first.replay⟩

theorem followUp_arrivals (replay : List (Key × Nat)) (d : FlowDriverState) (result : FlowResult) :
    (FlowDriverState.followUp replay d result).arrivalRows = d.arrivalRows
      ∧ (FlowDriverState.followUp replay d result).arrivalsMade = d.arrivalsMade := by
  unfold FlowDriverState.followUp
  split <;> exact ⟨rfl, rfl⟩

theorem handle_arrivals (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (event : QueueEvent) :
    ArrivalsFrame s (handle cfg env s event) := by
  cases event with
  | start task attempt running slots =>
    simp only [handle]
    split <;> (try split) <;> exact ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
  | finished result =>
    exact ⟨rfl, rfl, (followUp_arrivals _ _ _).1, (followUp_arrivals _ _ _).2, rfl,
      FlowDriverState.followUp_startedKeys _ _ _, rfl⟩
  | asked task number => rw [handle_asked]; exact ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
  | _ => exact ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩

theorem withQueue_arrivals (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (q : QueueState) :
    ArrivalsFrame s (s.withQueue cfg env q) := by
  have each : ∀ (events : List QueueEvent) (s : PipelineState), ArrivalsFrame s (events.foldl (handle cfg env) s) := by
    intro events
    induction events with
    | nil => intro s; exact ArrivalsFrame.refl s
    | cons event rest ih => intro s; exact (handle_arrivals cfg env s event).trans (ih _)
  exact ArrivalsFrame.trans (t := { s with queue := q }) ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩ (each _ _)

theorem cancelEach_arrivals (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), ArrivalsFrame s (keys.foldl (cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s; exact ArrivalsFrame.refl s
  | cons key rest ih =>
    intro s
    refine ArrivalsFrame.trans ?_ (ih _)
    unfold cancelOne
    dsimp only
    split
    · exact (withQueue_arrivals cfg env s _).trans ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
    · exact withQueue_arrivals cfg env s _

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
flow call and number, with its marks; each row the run lost is one the driver recorded; and it lost
one row of an `Arrivals` at most. -/
structure ArrivalsKept (cfg : PipelineConfig) (s : PipelineState) : Prop where
  ended : s.arrivals.tail = []
  rows : s.arrivals.rows cfg.arrivalsFormat
    = s.records ++ s.driver.arrivalRows.reverse.filter (writtenUnder s.arrivalsLost)
  oracles : ∀ a ∈ s.driver.arrivalsMade, a.oracle = recordOf s.records a.call.id a.number
  marks : ∀ a ∈ s.driver.arrivalsMade, a.marks = marksOf s.records a.call.id a.number
  lostRows : ∀ entry ∈ s.arrivalsLost, ∃ row ∈ s.driver.arrivalRows,
    row.call = entry.1 ∧ row.arrivals = entry.2.1 ∧ row.place = entry.2.2
  lostOnce : (s.arrivalsLost.map fun entry => (entry.1, entry.2.1)).Nodup

theorem ArrivalsKept.frame {cfg : PipelineConfig} {s t : PipelineState} (h : ArrivalsKept cfg s)
    (frame : ArrivalsFrame s t) : ArrivalsKept cfg t := by
  refine ⟨by rw [frame.arrivals]; exact h.ended,
    by rw [frame.arrivals, frame.records, frame.rows, frame.lost]; exact h.rows, fun a mem => ?_, fun a mem => ?_,
    fun entry mem => ?_, by rw [frame.lost]; exact h.lostOnce⟩
  · rw [frame.records]
    exact h.oracles a (frame.made ▸ mem)
  · rw [frame.records]
    exact h.marks a (frame.made ▸ mem)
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
    refine ⟨logSame.2, ?_, oracles, marks, fun entry mem => ?_, ?_⟩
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
      refine ⟨logSame.2, ?_, oracles, marks, fun entry mem => ?_, ?_⟩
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
        refine ⟨by rw [logIs]; exact endedAfter _, ?_, oracles, marks, fun entry mem => ?_, ?_⟩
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
        refine ⟨by rw [logIs]; exact h.ended, ?_, oracles, marks, fun entry mem => ?_, ?_⟩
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
    List.nodup_nil⟩
  show (s.arrivalsRead cfg env).rows cfg.arrivalsFormat = (s.arrivalsRead cfg env).rows cfg.arrivalsFormat ++ []
  rw [List.append_nil]

/-- In every state an invocation reaches, the arrivals log is as `ArrivalsKept` says. -/
theorem Reachable.arrivalsKept {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) : ArrivalsKept cfg s := by
  induction h with
  | start => exact ⟨rfl, rfl, (fun _ mem => nomatch mem), (fun _ mem => nomatch mem), (fun _ mem => nomatch mem),
      List.nodup_nil⟩
  | @called _ _ s env call decl unit asked after node _ made _ ih =>
    rw [taskCall_called made]
    exact (ih.frame (t := { s with graph := (s.graphCall call decl unit asked after).1 })
      ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩).driveKeeps
      env (FlowDriverState.add_quiet s.driver call node.key env.task.cancellable).toKeeps [env.task]
  | @refused _ _ s env call decl unit asked after why _ refused ih =>
    rw [taskCall_refused refused]
    exact ih.frame ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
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
  | take _ _ _ _ _ _ ih => exact ih.frame ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
  | ask _ _ _ _ _ ih => exact ih.frame ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
  | emit _ _ _ _ _ _ ih => exact ih.frame ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
  | @poll _ _ s key _ _ _ ih =>
    refine ih.frame ?_
    unfold PipelineState.poll
    split
    · exact ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
    · split
      · refine ⟨rfl, rfl, ?_, ?_, rfl, FlowDriverState.emitted_startedKeys _ _, rfl⟩ <;>
          (unfold FlowDriverState.emitted; split <;> rfl)
      · exact ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
  | reserve _ _ _ _ ih => exact ih.frame ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
  | settle _ _ _ _ ih => exact ih.frame ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
  | personNotice _ _ _ ih => exact ih.frame ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
  | notify _ _ _ ih => exact ih.frame ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
  | question _ _ _ _ _ _ _ ih => exact ih.frame ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
  | @pollAsk _ _ s key written _ _ _ ih =>
    exact ih.frame (by rw [(pollAsk_step cfg s key written).shape]; exact ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩)
  | handAnswer _ _ _ _ _ _ _ ih => exact ih.frame ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩
  | @answer _ _ s key number text _ ih =>
    exact ih.frame (by rw [(answer_step cfg s key number text).shape]; exact ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩)
  | @closeAsked _ _ s env ready now lost _ ih =>
    exact ih.frame (by rw [(closeAsked_step cfg s env ready now lost).shape]; exact ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩)
  | iterateAsks env _ _ _ _ ih =>
    exact ih.driveKeeps env (FlowDriverState.AsksOnly.quiet (FlowDriverState.iterateAsks_only _ _ _)).toKeeps _
  | nextAsk env _ _ _ ih =>
    exact ih.driveKeeps env (FlowDriverState.AsksOnly.quiet (FlowDriverState.nextAsk_only _ _ _)).toKeeps _
  | closeAsks env _ _ ih =>
    exact ih.driveKeeps env (FlowDriverState.AsksOnly.quiet (FlowDriverState.closeAsks_only _ _)).toKeeps _
  | resume env appending _ _ _ _ => exact resume_arrivalsKept cfg env _ appending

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
  | settle _ _ _ _ ih => exact ih
  | personNotice _ _ _ ih => exact ih
  | notify _ _ _ ih => exact ih
  | question _ _ _ _ _ _ _ ih => exact ih
  | @pollAsk _ _ s key written _ _ _ ih => rw [(pollAsk_step cfg s key written).shape]; exact ih
  | handAnswer _ _ _ _ _ _ _ ih => exact ih
  | @answer _ _ s key number text _ ih => rw [(answer_step cfg s key number text).shape]; exact ih
  | @closeAsked _ _ s env ready now lost _ ih => rw [(closeAsked_step cfg s env ready now lost).shape]; exact ih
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
    exact started_drive env _ (same (s := { s with graph := (s.graphCall call decl unit asked after).1 }) ih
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
  | settle _ _ _ _ ih => exact ih
  | personNotice _ _ _ ih => exact ih
  | notify _ _ _ ih => exact ih
  | question _ _ _ _ _ _ _ ih => exact ih
  | @pollAsk _ _ s key written _ _ _ ih => rw [(pollAsk_step cfg s key written).shape]; exact ih
  | handAnswer _ _ _ _ _ _ _ ih => exact ih
  | @answer _ _ s key number text _ ih => rw [(answer_step cfg s key number text).shape]; exact ih
  | @closeAsked _ _ s env ready now lost _ ih => rw [(closeAsked_step cfg s env ready now lost).shape]; exact ih
  | iterateAsks env _ _ _ _ ih => exact started_drive env _ (same ih rfl)
  | nextAsk env _ _ _ ih => exact started_drive env _ (same ih rfl)
  | closeAsks env _ _ ih => exact started_drive env _ (same ih rfl)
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
theorem skippedOf_of_mem {d : FlowDriverState} {key : Key} {n m : Nat}
    (mem : ({ key := key, stop := Stop.skipped, emitted := n, asked := m } : FlowResult) ∈ d.resultsOf key) :
    d.skippedOf key = true := by
  obtain ⟨held, _⟩ := FlowDriverState.mem_resultsOf.mp mem
  unfold FlowDriverState.skippedOf
  simp only [Bool.or_eq_true, List.any_eq_true, Bool.and_eq_true, beq_iff_eq]
  rcases held with kept | replayed | given
  · exact Or.inl (Or.inr ⟨_, kept, rfl, rfl⟩)
  · obtain ⟨entry, entryMem, is⟩ := List.mem_map.mp replayed
    exact Or.inl (Or.inl ⟨entry, entryMem, by rw [is], by rw [is]⟩)
  · exact Or.inr ⟨_, given, rfl, rfl⟩

/-- The run marks an item of a task the resume skipped with the attempt the skip gives: the id of
the key's last journal row as the invocation began, for its result, and the life that row names, for
its rows. -/
theorem markOf_skipped {cfg : PipelineConfig} {s : PipelineState} {item : ArrivalItem}
    (skipped : s.skippedKey item.key = true) :
    s.markOf cfg item = match item.row with
      | some _ => ((s.lastRows.find? (·.key == item.key)).bind (·.emittedLife)).map .life
      | none => (s.lastRows.find? (·.key == item.key)).map fun row => .attempt row.attemptId := by
  unfold markOf
  rw [ite_eq_left skipped]
  cases item.row <;> rfl

/-- A task whose result the queue's log tells of as skipped is a skipped key. -/
theorem skippedKey_of {s : PipelineState} {result : TaskResult} (finished : QueueEvent.finished result ∈ s.queue.log)
    (skipped : result.stop = Stop.skipped) : s.skippedKey result.task.key = true := by
  unfold skippedKey
  exact List.any_eq_true.mpr ⟨_, finished, by simp [skipped]⟩

/-- Across invocations, an `Arrivals` takes the record of the earlier invocation, in its order,
while the record's items can be had from it, and goes on in the order its items arrive where one
cannot. Of an `Arrivals` of an invocation that follows its record, where the record names an item
at its place, when the flow code had added, by then, the source of that item, so that the item is
the next of one of its sources (`offers`, which flow code's determinism gives: the flow code adds
the same sources in the same order as it did in the invocation that recorded the item), and the
resume skipped the item's task (`Invocations.skipped_reuses`): the `Arrivals` was given the record
the resume read for its flow call and number; the run marks the item with the attempt the skip
gives, the place of the key's last journal row as the invocation began, a row the resume read, for
a result, and the life that row names, for a row; and when its flow code asks it for its next item,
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
    {result : TaskResult} (finished : QueueEvent.finished result ∈ s.queue.log) (skipped : result.stop = Stop.skipped)
    (its : result.task.key = item.key) :
    a.oracle = recordOf (began.arrivals.rows cfg.arrivalsFormat) a.call.id a.number
      ∧ (∃ row, s.lastRows.find? (·.key == item.key) = some row ∧ row ∈ journalRows cfg.format began.journal
          ∧ s.markOf cfg item = match item.row with
            | some _ => row.emittedLife.map .life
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
  obtain ⟨row, rowFound, rowRead, _, _, _, _, _, _, _, _, n, _, inResults, every, unstarted, _, _, whole, _⟩ :=
    chain.skipped_reuses apart h here finished skipped
  have skippedKeyIs : s.skippedKey item.key = true := its ▸ skippedKey_of finished skipped
  rw [its] at inResults every unstarted whole rowFound
  have notStarted : startedOf s.queue.log item.key = false := startedOf_false unstarted
  have skippedOf : s.driver.skippedOf item.key = true := skippedOf_of_mem inResults
  have marked : s.markOf cfg item = match item.row with
      | some _ => row.emittedLife.map .life
      | none => some (.attempt row.attemptId) := by
    rw [markOf_skipped skippedKeyIs, rowFound]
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
        rw [envStarted, isDone, recorded]
        rfl
      rw [unfolded, ite_eq_right (by simp [recorded]), ite_eq_left (by simp [lost])]
      refine Or.inr (Or.inr ⟨rfl, rfl, ?_⟩)
      unfold FlowDriverState.fromRecord at recorded
      rw [skippedOf, Bool.and_true, envMark] at recorded
      cases given : s.driver.givenItem item
      · refine Or.inl ⟨rfl, ?_⟩
        unfold FlowDriverState.givenItem at given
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
invocation began, for a result, and the life of emitted rows that row names, for a row. -/
theorem Invocations.arrivals_same_attempt {cfg : PipelineConfig}
    {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState}
    (chain : Invocations cfg done began) (apart : ∀ inv ∈ done, (inv.2.1.map (·.id)).Nodup)
    {ids : List Task} {s : PipelineState} (h : Reachable cfg began ids s) (here : (ids.map (·.id)).Nodup)
    {a : Arrivals} (mem : a ∈ s.driver.arrivalsMade) (opened : a.state = .«open») (follows : a.follows = true)
    {item : ArrivalItem} (at_ : a.oracle[a.taken.length]? = some item) (sourced : s.driver.offers a item = true)
    {result : TaskResult} (finished : QueueEvent.finished result ∈ s.queue.log) (skipped : result.stop = Stop.skipped)
    (its : result.task.key = item.key)
    (gives : (s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).2 = .item item)
    (still : ∀ b, (s.driver.nextArrival (s.arrivalsEnv cfg) a.call a.id).1.arrivalsOf a.id = some b → b.follows = true) :
    ∃ row, s.lastRows.find? (·.key == item.key) = some row ∧ row ∈ journalRows cfg.format began.journal
      ∧ a.markAt = match item.row with
        | some _ => row.emittedLife.map .life
        | none => some (.attempt row.attemptId) := by
  obtain ⟨_, ⟨row, rowFound, rowRead, marked⟩, cases⟩ :=
    chain.arrivals_take_record apart h here mem opened follows at_ sourced finished skipped its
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
    (result_ : item.row = none)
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
    chain.arrivals_same_attempt apart h here mem opened follows at_ sourced finished skipped its gives still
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

/-- In every state a run reaches, an `Arrivals` that waits is not one whose next read would not wait
(`FlowDriverState.goesOn`): the run tells the driver of each task the queue starts, and the driver
wakes each `Arrivals` that waits as soon as it can take an item or must leave its record. -/
theorem Reachable.arrivals_woken {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) :
    ∀ a ∈ s.driver.arrivalsMade, a.waiting = true → s.driver.goesOn a = false :=
  h.components.driver.waiting_woken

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

end Contraagent
