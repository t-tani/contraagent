import Contraagent.Pipeline.Pipeline.Kept

/-!
# A resume reuses only what a task produced under the same inputs

A resume skips a task when its key's last journal row shows that an earlier attempt finished
it, and gives the flow driver, for the task, the result the resume makes of that row
(`skippedResult`): a finished attempt's result is final, whatever notices or answers reached it.
The argument that this is sound has three points. Flow code is deterministic, so the tasks it
creates, their params and the notices and answers it sends follow from the rows and results it
reads. The record of a skipped task is one result the task could give: it was recorded under
the inputs the fingerprint compares, and what its sessions were handed while it ran is part of
the record. And a skipped task gives the flow code its recorded rows and its result as the
recorded attempt did, so a flow call that reads only skipped tasks takes the path it took
before; the notices and answers it sends again reach a task that ended, and add no notice and no
answer to its log (`Reachable.skipped_sends_unhanded`).

`Invocations.skipped_reuses` proves the second point of every run, and of the third, that the
flow code reads the rows and the result that were recorded, from the queue's log alone: for a
`finished` event of a `skipped` result in the queue's log of an invocation, of the task of key
`k`. The driver gives the results of skipped tasks in the order of the first run
(`next_least`), and the rows of a key before its result (`give_result_after_rows`).

- The task is the task its task call in the invocation made (`PipelineEnv.task`, which
  `Reachable` records in `ids`), with the id `uuid4` made for it there; or, for a task whose
  fingerprint is complete only as it starts, that task with the fingerprint, the outside
  state's digest and their parts that a runner gave as the queue asked it
  (`QueueEnv.started`, `Called`). Of what the graph decides, it is its node's (`Wired`).
- The key's last row, which the invocation read as it began, is one that an append of the
  journal's log was given, a row the run recorded of an attempt, every byte of its line on disk,
  and not what a cut write left (`journalRows_recorded`, `Log.Reachable.rows_whole`). An append
  that a full disk cut short may still have left every byte of its row; ended later, that line
  is the row, whole.
- The queue's skip accepted the task, for no runner returns `skipped`
  (`Reachable.skipped_accepted`), and the queue's skip is the resume's. So the row holds the
  fingerprint the task is judged by; the recorded attempt ended ok and not `partial`; the
  task's `on_resume` is not `runAgain`; and its output reads (`resumeSkip_sound`). The fingerprint covers
  the task's params, its input files and its outside state, so these have the digests that the
  recorded attempt's had; what that means for the task's work rests on SHA-256.
- No attempt of the task that the end of an earlier invocation cut, and none whose row could not
  be written, is one the resume goes by: the key is not one the resume named as cut, so every
  in-flight marker of the key that the resume read is followed by a row of the key
  (`unfinished_not_skipped`); of every marker of the key that any earlier invocation left as it
  ended, the journal the resume read holds a row of the key from the marker's place on, and
  every task of the key that ran as an earlier invocation ended, its life of emitted rows begun
  or its kind one that emits none, left such a marker, for a task whose life could not begin did
  not start and ran no session (`Reachable.unbegun_unrun`); and of every attempt of the key in
  an earlier invocation whose row could not be written, the journal holds a row of the key from
  the place its marker held on (`Invocations.skipped_followed`). So the key's
  last row was recorded after every attempt of the task that an end cut began, and after every
  attempt of it whose row could not be written, and the task's output file holds what that row's
  attempt, or a later finished one, left.
- The run recorded the row from the key's notices log `N` at a `result` event of an earlier
  invocation. Every row that hands a session of the recorded life a notice or an answer, before
  the row or after it, in any invocation, is a row of `N`, and every notice or answer it hands is
  one that `N` holds (`Invocations.skipped_handed_recorded`). So the task's inputs were its
  params, its files and its outside state, which the fingerprint compares; what it was sent while
  it ran, by a person or by flow code, it was handed from the log the record holds, which the
  resume does not compare.
- The row names no life of the key's emitted rows, and the count is 0; or a life that is
  complete in the key's log, whose `n` rows are numbered 0, 1, …, n − 1 in the file. The driver
  got the result the resume gives, which counts `n`, with the reason of the cancel the run recorded
  of the key when it recorded one (`Reachable.reasons`), and no other result of the key; the task
  never started in the invocation, and no row of the key was polled; the flow code was given at
  most `n` rows of the key, and all `n` once the key's result was given; and every
  `EmittedRows` of the key that ended got the rows 0 to `n − 1`
  (`Reachable.skipped_rows`).

The first point stays outside the proof: flow code must be deterministic between awaits.
contraagent's flow loop has no clock, no threads and no I/O of its own, but the specification
does not run flow code. The theorem assumes of the outside only what the run's other theorems
do: the ids `uuid4` made in each invocation do not collide. What it assumes of the runner are
the premises of a task's end (`PipelineState.Reachable.done`).
-/

namespace Contraagent

namespace PipelineState

/-- A resume reuses only what a task produced under the same inputs. For a `finished` event of a
`skipped` result in the queue's log of an invocation of a run, of the task of key `k`, when the
ids `uuid4` made in each invocation do not collide, the key's row in the invocation's `lastRows`
is one the journal read as the invocation began, and:

(a) the row is one that an append of the journal's log was given, of the rows the run recorded
of attempts, every byte of its line on disk, and not what a cut write left; the task is the task
its task call in the invocation made, or, for a task whose fingerprint is complete only as it
starts, that task with the fingerprint, the outside state's digest and their parts a runner
gave; of what the graph
decides, the task is its node's; the queue's skip accepted it, with the answers of the outside
of the step in which it asked: the row holds the fingerprint the task is judged by, the
recorded attempt ended ok and not `partial`, the task's `on_resume` is not `runAgain`, the key is not
one whose attempt the end of the previous invocation cut, and its output reads; every in-flight
marker of `k` that the resume read is followed by a row of `k`; and of every earlier invocation,
every in-flight marker of `k` it left as it ended is followed by a row of `k` in the journal the
invocation read as it began, every task of `k` that ran as it ended, its life of emitted rows
begun or its kind one that emits none, left such a marker, and of every result of `k` whose row
could not be written in it, of an attempt that started with a marker at a place, the journal
holds a row of `k` from that place on;

(b) the run recorded the row from the key's notices log `N`, and the key's log is `N` with rows
after it; every row of it, in any invocation, that hands a session of the recorded life a notice
or an answer is a row of `N`, and every notice or answer it hands is one the rows of `N` before it
hold: the notices and answers the recorded life was handed are part of the record, and the skip
compares none of them;

(c) for a count `n`: the row names no life of the key's emitted rows and `n` is 0, or it names a
life that is complete in the key's log with `n` rows numbered 0, 1, …, n − 1; the driver got the
skipped result that counts `n` rows and the questions of that life (`skipAsks`), with the reason the
cancels log records of `k`, and no other result of `k`; the log shows no task of `k` start,
and no row of `k` was polled; the flow code was given at most `n` rows of `k`, and all `n` once
`k` is done; and every `EmittedRows` of `k` that ended got the rows 0 to `n − 1`. -/
theorem Invocations.skipped_reuses {cfg : PipelineConfig}
    {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState}
    (chain : Invocations cfg done began) (apart : ∀ inv ∈ done, (inv.2.1.map (·.id)).Nodup)
    {ids : List Task} {s : PipelineState} (h : Reachable cfg began ids s)
    (here : (ids.map (·.id)).Nodup) {result : TaskResult}
    (finished : QueueEvent.finished result ∈ s.queue.log) (skipped : result.stop = Stop.skipped) :
    ∃ row, s.lastRows.find? (·.key == result.task.key) = some row ∧ row ∈ journalRows cfg.format began.journal
      -- (a) The recorded attempt was under the inputs the fingerprint compares.
      ∧ (∃ recorded : List JournalRow, Log.Reachable began.journal (recorded.map cfg.format.render)
          ∧ row ∈ recorded ∧ cfg.format.render row ∈ began.journal.read
          ∧ ∀ R ∈ recorded, ∃ r attempt filledAfter filledFile life N,
              R = recordAttempt r attempt filledAfter filledFile life N)
      ∧ (∃ made ∈ ids, result.task = made
          ∨ (made.fingerprintAtStart = true ∧ ∃ starting : QueueEnv, result.task = starting.started made))
      ∧ (∃ node ∈ s.graph.nodes, result.task.graphPart = node.task result.task.id)
      ∧ ((∃ env judgedTask fingerprint, (s.queueEnv cfg env).skip result.task = true
            ∧ judged (s.resumeEnv cfg env) s.lastRows row result.task = some (judgedTask, fingerprint)
            ∧ row.fingerprint = fingerprint ∧ row.ok = true ∧ row.stop ≠ Stop.«partial»
            ∧ result.task.onResume ≠ .runAgain ∧ s.unfinished.contains result.task.key = false
            ∧ env.reads result.task = true)
          -- or the task is one whose cancel the run recorded, which the resume gives from its record
          ∨ (s.cancelReplays cfg result.task.key = true ∧ s.unfinished.contains result.task.key = false
            ∧ (row.ok = true ∨ row.stop = Stop.cancelled)))
      ∧ (∃ (ended : PipelineState) (env : PipelineEnv) (appending : Option TaskResult) (taken : Bool),
          began = ended.resume cfg env appending taken
          ∧ ∀ place, (result.task.key, place) ∈ markersRead env (journalRows cfg.format began.journal) ended.inflight →
              ∃ r ∈ (journalRows cfg.format began.journal).drop place, r.key = result.task.key)
      ∧ (∀ inv ∈ done, (∀ place, (result.task.key, place) ∈ inv.2.2.inflight →
            ∃ r ∈ (journalRows cfg.format began.journal).drop place, r.key = result.task.key)
          ∧ (∀ e ∈ inv.2.2.queue.running, e.task.key = result.task.key → inv.2.2.unbegun cfg e.task.key = false →
            ∃ place, (result.task.key, place) ∈ inv.2.2.inflight)
          ∧ ∀ place, (result.task.key, some place) ∈ inv.2.2.failed →
            ∃ r ∈ (journalRows cfg.format began.journal).drop place, r.key = result.task.key)
      -- (b) What its sessions were handed is part of the record.
      ∧ (∃ N rest, (∃ r attempt filledAfter filledFile life, r.task.key = result.task.key
            ∧ row = recordAttempt r attempt filledAfter filledFile life N)
          ∧ s.noticesOf cfg result.task.key = N ++ rest ∧ Notices.Reachable N
          ∧ ∀ before handing after, s.noticesOf cfg result.task.key = before ++ handing :: after →
              Notices.hands handing = true → Notices.life before = Notices.life N →
              (∃ later, N = before ++ handing :: later)
                ∧ ∀ m ∈ Notices.handedBy handing, m < Notices.sentCount before
                  ∧ (Notices.notices (s.noticesOf cfg result.task.key))[m]? = (Notices.notices N)[m]?)
      -- (c) The driver gives the flow code the rows the recorded life holds.
      ∧ ∃ n, ((row.emittedLife = none ∧ n = 0)
            ∨ ∃ life, row.emittedLife = some life
              ∧ Emitted.countOf life (s.emittedOf cfg result.task.key) = some n
              ∧ Emitted.complete life (s.emittedOf cfg result.task.key) = true
              ∧ (Emitted.rowsOf life (s.emittedOf cfg result.task.key)).map (·.1) = List.range n)
        ∧ ({ key := result.task.key, stop := Stop.skipped, emitted := n, asked := s.skipAsks cfg result.task.key,
              reason := s.cancelOf cfg result.task.key } : FlowResult) ∈ s.driver.resultsOf result.task.key
        ∧ (∀ r ∈ s.driver.resultsOf result.task.key,
            r = { key := result.task.key, stop := Stop.skipped, emitted := n, asked := s.skipAsks cfg result.task.key,
                  reason := s.cancelOf cfg result.task.key })
        ∧ (∀ task attempt running slots, QueueEvent.start task attempt running slots ∈ s.queue.log →
            task.key ≠ result.task.key)
        ∧ s.polled.lookup result.task.key = none
        ∧ s.driver.rowsGiven result.task.key ≤ n
        ∧ (s.driver.isDone result.task.key = true → s.driver.rowsGiven result.task.key = n)
        ∧ ∀ rows ∈ s.driver.emittedRows, rows.key = result.task.key → rows.state = .ended →
            rows.numbers = List.range n := by
  obtain ⟨env, skips, row, N, rest, found, held, recorded, notices, reachedN, _, handedIn⟩ :=
    chain.skipped_handed_recorded apart h finished skipped
  obtain ⟨skipRow, skipFound, uncut, okOrCancelled⟩ := queueEnv_skip_row s env result.task skips
  rw [found] at skipFound
  obtain rfl := Option.some.inj skipFound
  have aPart : (∃ env judgedTask fingerprint, (s.queueEnv cfg env).skip result.task = true
        ∧ judged (s.resumeEnv cfg env) s.lastRows row result.task = some (judgedTask, fingerprint)
        ∧ row.fingerprint = fingerprint ∧ row.ok = true ∧ row.stop ≠ Stop.«partial»
        ∧ result.task.onResume ≠ .runAgain ∧ s.unfinished.contains result.task.key = false
        ∧ env.reads result.task = true)
      ∨ (s.cancelReplays cfg result.task.key = true ∧ s.unfinished.contains result.task.key = false
        ∧ (row.ok = true ∨ row.stop = Stop.cancelled)) := by
    cases replays : s.cancelReplays cfg result.task.key
    · have resumed : (resumeSkip (s.resumeEnv cfg env) s.lastRows {} result.task).2 = true := by
        simpa [queueEnv, replays] using skips
      obtain ⟨judgedRow, judgedTask, fingerprint, judgedFound, same, ok, whole, kept, rerun, reads, uncut', _⟩ :=
        resumeSkip_sound (s.resumeEnv cfg env) s.lastRows {} result.task resumed
      rw [found] at judgedFound
      obtain rfl := Option.some.inj judgedFound
      exact .inl ⟨env, judgedTask, fingerprint, skips, same, kept, ok, whole, rerun, uncut', reads⟩
    · exact .inr ⟨rfl, uncut, okOrCancelled⟩
  obtain ⟨⟨rowsRow, rowsFound, none_, some_⟩, given, each, unstarted, unpolled, within, whole', _, ended⟩ :=
    h.skipped_rows here finished skipped
  rw [found] at rowsFound
  obtain rfl := Option.some.inj rowsFound
  have named : (row.emittedLife = none ∧ s.skipCount cfg result.task.key = 0)
      ∨ ∃ life, row.emittedLife = some life
        ∧ Emitted.countOf life (s.emittedOf cfg result.task.key) = some (s.skipCount cfg result.task.key)
        ∧ Emitted.complete life (s.emittedOf cfg result.task.key) = true
        ∧ (Emitted.rowsOf life (s.emittedOf cfg result.task.key)).map (·.1)
          = List.range (s.skipCount cfg result.task.key) := by
    cases names : row.emittedLife with
    | none => exact .inl ⟨rfl, none_ names⟩
    | some life => exact .inr ⟨life, rfl, some_ life names⟩
  have got := given env
  rw [withCancel_eq s rfl, skippedResult_count] at got
  obtain ⟨⟨_, called, made⟩, _⟩ := (h.wired here).given.log _ finished
  -- The row is one an append of the journal was given whole.
  obtain ⟨_, handed, reachedLog, keptRows⟩ := (chain.keptLife apart).1
  have inHanded := journalRows_recorded cfg.format reachedLog row held
  have allRecorded : ∀ R ∈ handed, ∃ r attempt filledAfter filledFile life N,
      R = recordAttempt r attempt filledAfter filledFile life N := fun R mem => by
    obtain ⟨_, N, _, ⟨r, attempt, filledAfter, filledFile, life, _, is⟩, _⟩ := keptRows R mem
    exact ⟨r, attempt, filledAfter, filledFile, life, N, is⟩
  -- Every marker of the key the resume read is followed by a row of the key.
  have markers : ∃ (ended : PipelineState) (env : PipelineEnv) (appending : Option TaskResult) (taken : Bool),
      began = ended.resume cfg env appending taken
      ∧ ∀ place, (result.task.key, place) ∈ markersRead env (journalRows cfg.format began.journal) ended.inflight →
          ∃ r ∈ (journalRows cfg.format began.journal).drop place, r.key = result.task.key := by
    have inRows : row ∈ s.lastRows := List.mem_of_find?_eq_some found
    rw [h.lastRows_began] at inRows
    rcases h.began_resumed with rfl | ⟨_, _, ended₀, env₀, appending₀, taken₀, _, _, _, rfl⟩
    · cases inRows
    · refine ⟨ended₀, env₀, appending₀, taken₀, rfl, fun place marked => ?_⟩
      refine Classical.byContradiction fun noRow => ?_
      have none_since : ∀ r ∈ (journalRows cfg.format (ended₀.resume cfg env₀ appending₀ taken₀).journal).drop place,
          r.key ≠ result.task.key := fun r mem same => noRow ⟨r, mem, same⟩
      -- A marker no row follows names the key as cut, and the skip goes only by an uncut key.
      have listed : result.task.key ∈ unfinishedKeys (journalRows cfg.format (ended₀.resume cfg env₀ appending₀ taken₀).journal)
          (markersRead env₀ (journalRows cfg.format (ended₀.resume cfg env₀ appending₀ taken₀).journal) ended₀.inflight) := by
        refine List.mem_map.mpr ⟨(result.task.key, place), List.mem_filter.mpr ⟨marked, ?_⟩, rfl⟩
        simp only [Bool.not_eq_true', List.any_eq_false, beq_iff_eq]
        exact fun r mem => none_since r mem
      have cutNow : s.unfinished.contains result.task.key = true := by
        rw [h.unfinished_began]
        exact List.contains_iff_mem.mpr listed
      rw [cutNow] at uncut
      cases uncut
  exact ⟨row, found, held, ⟨handed, reachedLog, inHanded, Log.Reachable.rows_whole cfg.format reachedLog held,
      allRecorded⟩, called, made,
    aPart, markers,
    chain.skipped_followed h finished skipped, ⟨N, rest, recorded, notices, reachedN, handedIn⟩,
    s.skipCount cfg result.task.key, named, got, each, unstarted, unpolled, within, whole', ended⟩

/-- What a resume gives the flow code of a task the queue skipped, as one that finished before or as
one whose cancel the run recorded (`cancelReplays`) alike: the key's last journal row as the
invocation began names no life of its emitted rows and the count is 0, or a life that is complete in
the key's log with its `n` rows numbered 0, 1, …, n − 1; the driver got the skipped result that
counts those `n` rows and the questions of that life, with the reason of the cancel the cancels log
records of the key, and no other result of it; the log shows no task of the key start, and no row of
it was polled; the flow code was given at most `n` rows of the key, and all `n` once its result was
given; and every `EmittedRows` of the key that ended got the rows 0 to `n − 1`. So a resume gives the
flow code the rows of the life the key's record names, in their order, before the result, which flow
code reads as the cancel with its reason when the cancels log records one. -/
theorem Invocations.skipped_given {cfg : PipelineConfig}
    {done : List (PipelineState × List Task × PipelineState)} {began : PipelineState}
    (chain : Invocations cfg done began) (apart : ∀ inv ∈ done, (inv.2.1.map (·.id)).Nodup)
    {ids : List Task} {s : PipelineState} (h : Reachable cfg began ids s)
    (here : (ids.map (·.id)).Nodup) {result : TaskResult}
    (finished : QueueEvent.finished result ∈ s.queue.log) (skipped : result.stop = Stop.skipped) :
    ∃ row, s.lastRows.find? (·.key == result.task.key) = some row ∧ row ∈ journalRows cfg.format began.journal
      ∧ ∃ n, ((row.emittedLife = none ∧ n = 0)
            ∨ ∃ life, row.emittedLife = some life
              ∧ Emitted.countOf life (s.emittedOf cfg result.task.key) = some n
              ∧ Emitted.complete life (s.emittedOf cfg result.task.key) = true
              ∧ (Emitted.rowsOf life (s.emittedOf cfg result.task.key)).map (·.1) = List.range n)
        ∧ ({ key := result.task.key, stop := Stop.skipped, emitted := n, asked := s.skipAsks cfg result.task.key,
              reason := s.cancelOf cfg result.task.key } : FlowResult) ∈ s.driver.resultsOf result.task.key
        ∧ (∀ r ∈ s.driver.resultsOf result.task.key,
            r = { key := result.task.key, stop := Stop.skipped, emitted := n, asked := s.skipAsks cfg result.task.key,
                  reason := s.cancelOf cfg result.task.key })
        ∧ (∀ task attempt running slots, QueueEvent.start task attempt running slots ∈ s.queue.log →
            task.key ≠ result.task.key)
        ∧ s.polled.lookup result.task.key = none
        ∧ s.driver.rowsGiven result.task.key ≤ n
        ∧ (s.driver.isDone result.task.key = true → s.driver.rowsGiven result.task.key = n)
        ∧ ∀ rows ∈ s.driver.emittedRows, rows.key = result.task.key → rows.state = .ended →
            rows.numbers = List.range n := by
  obtain ⟨env, _, row, _, _, found, held, _⟩ := chain.skipped_handed_recorded apart h finished skipped
  obtain ⟨⟨rowsRow, rowsFound, none_, some_⟩, given, each, unstarted, unpolled, within, whole', _, ended⟩ :=
    h.skipped_rows here finished skipped
  rw [found] at rowsFound
  obtain rfl := Option.some.inj rowsFound
  have named : (row.emittedLife = none ∧ s.skipCount cfg result.task.key = 0)
      ∨ ∃ life, row.emittedLife = some life
        ∧ Emitted.countOf life (s.emittedOf cfg result.task.key) = some (s.skipCount cfg result.task.key)
        ∧ Emitted.complete life (s.emittedOf cfg result.task.key) = true
        ∧ (Emitted.rowsOf life (s.emittedOf cfg result.task.key)).map (·.1)
          = List.range (s.skipCount cfg result.task.key) := by
    cases names : row.emittedLife with
    | none => exact .inl ⟨rfl, none_ names⟩
    | some life => exact .inr ⟨life, rfl, some_ life names⟩
  have got := given env
  rw [withCancel_eq s rfl, skippedResult_count] at got
  exact ⟨row, found, held, s.skipCount cfg result.task.key, named, got, each, unstarted, unpolled, within, whole',
    ended⟩

end PipelineState

/-- info: 'Contraagent.PipelineState.Invocations.skipped_reuses' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Invocations.skipped_reuses

end Contraagent
