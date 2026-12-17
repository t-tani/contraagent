import Contraagent.Pipeline.Pipeline.RunSpend

/-!
# The spend log once the run spent its cap, with no cap, and after a resume's charges were cut

Of the states an invocation of a run reaches (`PipelineState.Reachable`), four things that the
spend log (`spend.jsonl`) keeps. Each is proved by one induction over the states of an invocation,
which follows the run spend cap and the spend log alone (`Reachable.spend_induction`).

Within an invocation, the run spend cap holds but for one overshoot `δ` of each launch that runs at
once. A launch under a cap runs only while its round holds a reservation, and the reservations held
at a moment are those the spend log's rows then leave unsettled. When no prefix of the rows, from
those the invocation began with on, leaves more than `m` unsettled, the run spend cap moves by the
escrow's steps with at most `m` reservations held at once (`Reachable.steps_held`), so what the run
spent stays at most the larger of what it spent as the invocation began and the cap with `δ` for
each of the `m` (`Reachable.runSpent_le_held`). `Reachable.runSpent_le` takes for `m` the tasks the
queue may run at once, which bounds it.

Once the run spent its cap, it stays so for the invocation, and no round of the invocation
launches again. The run spend cap of each state is what the spend log's rows charge and the
reservations they leave unsettled (`Reachable.spend_rows`), so the run spent its cap in a state
whose log held the rows `P` exactly when `P` leaves no reservation unsettled and charges at least
the cap. Of every state of the invocation whose log holds such rows `P` with the rows the
invocation began with, the log holds `P` and nothing after it, and the run is spent out
(`Reachable.spentOut_final`): the invocation appended no `reserved` row, which every grant under
the cap appends before its launch, and no `charged` row, so it spent nothing more.

A run with no run spend cap reserves nothing (`RunSpend.reserve_uncapped`), so every row of its
spend log is a `charged` row (`Reachable.uncapped_charged`) and no reservation is unsettled
(`Reachable.uncapped_unsettled`). A resume of it, given a cap or none, counts what the `charged`
rows it reads charge, the rounds that ended, and nothing of a launch that the end of the
invocation cut (`resume_uncapped`).

A resume whose append of the charges of the unsettled reservations a full disk cut does not begin
its invocation (`Run._open_spend`), and the next resume reads the rows the first read, then the
first `k` of its charges, those that reached the disk whole. The charges are appended the latest
reservation first, and a charge settles the last reservation of its key, so the reservations then
unsettled are those whose charges did not reach the disk (`unsettled_take_charges`), and the next
resume counts what the first would have counted (`take_charges_counted`), whatever the rows: so it
is of every resume (`resume_cut_charges`).
-/

namespace Contraagent

/-! ## The charges a resume appends, cut short -/

/-- The `charged` rows of the last `k` reservations held, the latest first, settle those `k`, and
leave the others. -/
theorem foldl_take_charges :
    ∀ (k : Nat) (held : List (String × Cost)),
      ((held.reverse.take k).map fun h => SpendRow.charged h.1 h.2 true).foldl unsettledStep held
        = held.take (held.length - k)
  | 0, held => by simp
  | k + 1, held => by
    rcases List.eq_nil_or_concat held with rfl | ⟨init, last, rfl⟩
    · simp
    · rw [List.concat_eq_append, List.reverse_append, List.reverse_singleton, List.singleton_append,
        List.take_succ_cons, List.map_cons, List.foldl_cons, settleLast_concat,
        foldl_take_charges k init, List.length_append, List.length_singleton,
        List.take_append_of_le_length (by omega)]
      congr 1
      omega

/-- The first `k` of the charges a resume appends settle the last `k` reservations that were
unsettled, and leave the others unsettled: the charges are appended the latest reservation first,
and a charge settles the last reservation of its key. -/
theorem unsettled_take_charges (rows : List SpendRow) (k : Nat) :
    unsettled (rows ++ (chargeUnsettled rows).take k) = (unsettled rows).take ((unsettled rows).length - k) := by
  rw [unsettled_append, chargeUnsettled, ← List.map_take]
  exact foldl_take_charges k (unsettled rows)

/-- A resume that reads rows with the first `k` of the charges an earlier resume appended counts
what that resume counted: what the rows charge, and each reservation that was unsettled at its
amount. -/
theorem take_charges_counted (rows : List SpendRow) (k : Nat) :
    spentOf (rows ++ (chargeUnsettled rows).take k)
        + ((unsettled (rows ++ (chargeUnsettled rows).take k)).map (·.2)).sum
      = spentOf rows + ((unsettled rows).map (·.2)).sum := by
  rw [unsettled_take_charges rows k, spentOf_append, chargeUnsettled, ← List.map_take, List.take_reverse]
  have charged : spentOf ((((unsettled rows).drop ((unsettled rows).length - k)).reverse).map
      fun held => SpendRow.charged held.1 held.2 true)
      = (((unsettled rows).drop ((unsettled rows).length - k)).map (·.2)).sum := by
    unfold spentOf
    rw [List.map_map, List.map_reverse, List.sum_reverse_int]
    rfl
  rw [charged, List.map_take]
  have whole := congrArg List.sum (List.take_append_drop ((unsettled rows).length - k) ((unsettled rows).map (·.2)))
  rw [List.sum_append, ← List.map_drop] at whole
  unfold Cost at *
  omega


namespace PipelineState

/-! ## An induction over the states of an invocation -/

/-- What holds as each invocation begins, and is kept by each reservation that may reserve, each
settle that may settle and every other step, which changes neither the run spend cap nor the spend
log, holds in every state a run reaches. -/
theorem Reachable.spend_induction {cfg : PipelineConfig} (Q : PipelineState → PipelineState → Prop)
    (begins : Q (initial cfg) (initial cfg))
    (resumes : ∀ {began : PipelineState} {ids : List Task} {s : PipelineState} (env : PipelineEnv)
      (appending : Option TaskResult) (taken : Bool), Reachable cfg began ids s → Q began s → s.CutWrites cfg env appending →
        Q (s.resume cfg env appending taken) (s.resume cfg env appending taken))
    (keeps : ∀ {began : PipelineState} {ids : List Task} {s t : PipelineState}, Reachable cfg began ids s →
      Q began s → t.runSpend = s.runSpend → t.spend = s.spend → Q began t)
    (reserves : ∀ {began : PipelineState} {ids : List Task} {s : PipelineState} (key : Key) (need : Option Cost),
      Reachable cfg began ids s → Q began s → s.Reserves cfg key need → Q began (s.reserve cfg key need))
    (settles : ∀ {began : PipelineState} {ids : List Task} {s : PipelineState} (key : Key) (reported : Option Cost),
      Reachable cfg began ids s → Q began s → s.Settles cfg key reported → Q began (s.settle cfg key reported))
    {began : PipelineState} {ids : List Task} {s : PipelineState} (h : Reachable cfg began ids s) : Q began s := by
  have framed : ∀ {began : PipelineState} {ids : List Task} {s t : PipelineState}, Reachable cfg began ids s →
      Q began s → SpendFrame s t → Q began t :=
    fun reached held frame => keeps reached held frame.runSpend frame.spend
  induction h with
  | start => exact begins
  | called env call decl unit asked after _ reached _ _ ih =>
    exact framed reached ih (taskCall_frame cfg env _ call decl unit asked after)
  | refused env call decl unit asked after _ reached _ ih =>
    exact framed reached ih (taskCall_frame cfg env _ call decl unit asked after)
  | createTop env reached ih => exact framed reached ih (drive_frame cfg env _ _ _)
  | create env _ reached _ ih => exact framed reached ih (drive_frame cfg env _ _ _)
  | wait env _ _ reached _ ih => exact framed reached ih (drive_frame cfg env _ _ _)
  | give env reached ih => exact framed reached ih (drive_frame cfg env _ _ _)
  | cancelled env _ reached ih => exact framed reached ih (drive_frame cfg env _ _ _)
  | ended env _ _ reached ih => exact framed reached ih (drive_frame cfg env _ _ _)
  | closeStuck env _ reached ih => exact framed reached ih (drive_frame cfg env _ _ _)
  | endStuck env _ reached ih => exact framed reached ih (drive_frame cfg env _ _ _)
  | cancelRest env reached ih => exact framed reached ih (drive_frame cfg env _ _ _)
  | closeRest env reached ih => exact framed reached ih (drive_frame cfg env _ _ _)
  | iterate env _ _ reached _ ih => exact framed reached ih (drive_frame cfg env _ _ _)
  | nextRow env _ _ reached ih => exact framed reached ih (drive_frame cfg env _ _ _)
  | closeRows env _ reached ih => exact framed reached ih (drive_frame cfg env _ _ _)
  | arrivals env _ _ reached _ ih => exact framed reached ih (drive_frame cfg env _ _ _)
  | addSource env _ _ reached _ ih => exact framed reached ih (drive_frame cfg env _ _ _)
  | nextArrival env _ _ reached ih => exact framed reached ih (drive_frame cfg env _ _ _)
  | closeArrivals env _ reached ih => exact framed reached ih (drive_frame cfg env _ _ _)
  | started env _ reached _ ih => exact framed reached ih (drive_frame cfg env _ _ _)
  | pass env reached ih =>
    exact keeps reached ih (withQueue_spend cfg env _ _).1 (withQueue_spend cfg env _ _).2
  | done env _ _ _ reached _ _ _ _ _ _ ih =>
    exact keeps reached ih (withQueue_spend cfg env _ _).1 (withQueue_spend cfg env _ _).2
  | giveUp env reached ih =>
    exact keeps reached ih (withQueue_spend cfg env _ _).1 (withQueue_spend cfg env _ _).2
  | take _ _ _ reached _ _ ih => exact keeps reached ih rfl rfl
  | ask _ _ reached _ _ ih => exact keeps reached ih rfl rfl
  | emit _ _ _ reached _ _ ih => exact keeps reached ih rfl rfl
  | poll key reached _ _ ih => exact framed reached ih (poll_frame cfg _ key)
  | reserve key need reached allowed ih => exact reserves key need reached ih allowed
  | stop reached ih => exact keeps reached ih rfl rfl
  | settle key reported reached allowed ih => exact settles key reported reached ih allowed
  | personNotice _ _ reached ih => exact keeps reached ih rfl rfl
  | @notify _ _ s key id text reached ih =>
    exact keeps reached ih (by rcases notify_cases cfg s key id text with is | is <;> rw [is] <;> rfl)
      (by rcases notify_cases cfg s key id text with is | is <;> rw [is] <;> rfl)
  | question _ _ _ _ reached _ _ ih => exact keeps reached ih rfl rfl
  | @pollAsk _ _ s key written reached _ _ ih =>
    exact keeps reached ih (by rw [(pollAsk_step cfg s key written).shape]) (by rw [(pollAsk_step cfg s key written).shape])
  | handAnswer _ _ _ _ reached _ _ ih => exact keeps reached ih rfl rfl
  | @answer _ _ s key number text reached ih =>
    exact keeps reached ih (by rw [(answer_step cfg s key number text).shape]) (by rw [(answer_step cfg s key number text).shape])
  | @closeAsked _ _ s env ready now lost reached ih =>
    exact keeps reached ih (by rw [(closeAsked_step cfg s env ready now lost).shape]) (by rw [(closeAsked_step cfg s env ready now lost).shape])
  | iterateAsks env _ _ reached _ ih => exact framed reached ih (drive_frame cfg env _ _ _)
  | nextAsk env _ _ reached ih => exact framed reached ih (drive_frame cfg env _ _ _)
  | closeAsks env _ reached ih => exact framed reached ih (drive_frame cfg env _ _ _)
  | awaitOutcome env _ _ _ reached _ _ ih => exact framed reached ih (drive_frame cfg env _ _ _)
  | @deadline _ _ s env call seconds reached ih =>
    rcases deadline_cases cfg env s call seconds with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · exact framed reached ih (drive_frame cfg env _ _ _)
  | clock env reached ih => exact framed reached ih (drive_frame cfg env _ _ _)
  | attach env reached ih => exact framed reached ih (drive_frame cfg env _ _ _)
  | dueRecorded env reached ih => exact framed reached ih (drive_frame cfg env _ _ _)
  | readNotices _ reached ih => exact framed reached ih ⟨rfl, rfl, fun _ runs => runs⟩
  | cancelTask env key reason reached _ ih => exact framed reached ih (cancelTask_frame cfg env _ key reason)
  | resume env appending reached _ cut ih => exact resumes env appending _ reached ih cut

theorem spendOf_same {cfg : PipelineConfig} {s t : PipelineState} (spend : t.spend = s.spend) :
    t.spendOf cfg = s.spendOf cfg := by
  unfold spendOf; rw [spend]

/-- A reservation appends the `reserved` row of its grant, if it has one. -/
theorem SpendKept.reserve_spendOf {cfg : PipelineConfig} {s : PipelineState} (kept : SpendKept cfg s) (key : Key)
    (need : Option Cost) :
    (s.reserve cfg key need).spendOf cfg = s.spendOf cfg ++ reservedRows key (s.runSpend.reserve key need).2 :=
  spendOf_change (cfg := cfg) kept.ended _

/-- A settle appends its `charged` row: what it charged, marked when the round's cost was not
known. -/
theorem SpendKept.settle_spendOf {cfg : PipelineConfig} {s : PipelineState} (kept : SpendKept cfg s) (key : Key)
    (reported : Option Cost) : (s.settle cfg key reported).spendOf cfg = s.spendOf cfg ++ [s.chargedRow key reported] :=
  spendOf_change (cfg := cfg) kept.ended _

/-! ## Once the run spent its cap -/

/-- Under a cap `c`, whether the run spent its cap is whether the spend log's rows leave no
reservation unsettled and charge at least `c`: the run spend cap of a state is what its rows charge
and leave unsettled. -/
theorem SpendKept.spentOut_rows {cfg : PipelineConfig} {s : PipelineState} (kept : SpendKept cfg s) (c : Cost)
    (capped : cfg.maxRunSpend = some c) :
    s.runSpend.spentOut
      = ({ cap := some c, spent := spentOf (s.spendOf cfg), held := unsettled (s.spendOf cfg) } : RunSpend).spentOut := by
  unfold RunSpend.spentOut RunSpend.free RunSpend.reserved
  rw [kept.cap, kept.spent, kept.held, capped]

/-- Once the run spent its cap, it stays so for the invocation, and no round launches again: of a
state of an invocation under a cap `c`, when rows `rows` of its spend log, from the rows the
invocation began with on, leave no reservation unsettled and charge at least the cap, the log holds
no row after them, neither the `reserved` row of a grant nor a `charged` row, and the run is spent
out. -/
theorem Reachable.spentOut_final {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (c : Cost) (capped : cfg.maxRunSpend = some c)
    {rows : List SpendRow} (since : began.spendOf cfg <+: rows) (pre : rows <+: s.spendOf cfg)
    (spent : ({ cap := some c, spent := spentOf rows, held := unsettled rows } : RunSpend).spentOut = true) :
    s.spendOf cfg = rows ∧ s.runSpend.spentOut = true := by
  let Q : PipelineState → PipelineState → Prop := fun began s =>
    ∀ rows, began.spendOf cfg <+: rows → rows <+: s.spendOf cfg →
      ({ cap := some c, spent := spentOf rows, held := unsettled rows } : RunSpend).spentOut = true →
        rows = s.spendOf cfg
  have final : Q began s := by
    refine Reachable.spend_induction Q ?_ ?_ ?_ ?_ ?_ h
    · intro rows _ pre _
      exact List.prefix_nil.mp pre
    · intro began ids s env appending _ _ _ _ rows since pre _
      exact pre.eq_of_length (Nat.le_antisymm pre.length_le since.length_le)
    · intro began ids s t _ held _ spend rows since pre spent
      rw [spendOf_same spend] at pre ⊢
      exact held rows since pre spent
    · intro began ids s key need reached held allowed rows since pre spent
      have kept := (reached.spendSince 0).kept
      rw [kept.reserve_spendOf key need] at pre ⊢
      cases grant : (s.runSpend.reserve key need).2 with
      | granted amount =>
        cases amount with
        | none =>
          simp only [grant, reservedRows, List.append_nil] at pre ⊢
          exact held rows since pre spent
        | some a =>
          simp only [grant, reservedRows] at pre ⊢
          rcases List.prefix_concat_iff.mp pre with whole | earlier
          · exact whole
          · have same := held rows since earlier spent
            have out : s.runSpend.spentOut = true := by rw [kept.spentOut_rows c capped, ← same]; exact spent
            rw [RunSpend.reserve_spentOut s.runSpend key need out] at grant
            cases grant
      | waits =>
        simp only [grant, reservedRows, List.append_nil] at pre ⊢
        exact held rows since pre spent
      | spentOut =>
        simp only [grant, reservedRows, List.append_nil] at pre ⊢
        exact held rows since pre spent
    · intro began ids s key cost reached held allowed rows since pre spent
      have kept := (reached.spendSince 0).kept
      rw [kept.settle_spendOf key cost] at pre ⊢
      rcases List.prefix_concat_iff.mp pre with whole | earlier
      · exact whole
      · have same := held rows since earlier spent
        have out : s.runSpend.spentOut = true := by rw [kept.spentOut_rows c capped, ← same]; exact spent
        have unheld := ((RunSpend.spentOut_iff s.runSpend c (by rw [kept.cap, capped])).mp out).1
        rcases allowed.2.2.2 with none_ | mem
        · rw [kept.cap, capped] at none_; cases none_
        · rw [unheld] at mem; cases mem
  have same := final rows since pre spent
  refine ⟨same.symm, ?_⟩
  rw [(h.spendSince 0).kept.spentOut_rows c capped, ← same]
  exact spent

/-! ## For each launch that runs at once -/

/-- Within an invocation under a cap, the run spend cap moves by the escrow's reservations and
settles (`RunSpend.Steps`) with at most `m` reservations held at once, when no prefix of the spend
log's rows, from the rows the invocation began with on, leaves more than `m` unsettled, and every
`charged` row the invocation wrote costs at most the reservation of its key and `δ`. -/
theorem Reachable.steps_held {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (c δ : Cost) (capped : cfg.maxRunSpend = some c) (m : Nat)
    (atOnce : ∀ rows, began.spendOf cfg <+: rows → rows <+: s.spendOf cfg → (unsettled rows).length ≤ m)
    (within : ChargedWithin δ (s.spendOf cfg) (began.spendOf cfg).length) :
    RunSpend.Steps δ m began.runSpend s.runSpend := by
  let Q : PipelineState → PipelineState → Prop := fun began s =>
    (∀ rows, began.spendOf cfg <+: rows → rows <+: s.spendOf cfg → (unsettled rows).length ≤ m) →
      ChargedWithin δ (s.spendOf cfg) (began.spendOf cfg).length → RunSpend.Steps δ m began.runSpend s.runSpend
  refine Reachable.spend_induction Q ?_ ?_ ?_ ?_ ?_ h atOnce within
  · intro _ _
    exact .done _
  · intro began ids s env appending _ _ _ _ _ _
    exact .done _
  · intro began ids s t _ held runSpend spend atOnce within
    rw [spendOf_same spend] at atOnce within
    rw [runSpend]
    exact held atOnce within
  · intro began ids s key need reached held allowed atOnce within
    have since := reached.spendSince 0
    have rows := since.kept.reserve_spendOf key need
    have longer : s.spendOf cfg <+: (s.reserve cfg key need).spendOf cfg := by rw [rows]; exact List.prefix_append _ _
    have earlier := held (fun rows since pre => atOnce rows since (pre.trans longer)) (within.prefix longer)
    have room : ((s.runSpend.reserve key need).1).held.length ≤ m := by
      have after := (since.kept.reserve key need allowed).held
      have := atOnce _ (since.grows.trans longer) (List.prefix_refl _)
      rw [← after] at this
      exact this
    exact earlier.reserve_last key need allowed.2.2.2 room
  · intro began ids s key reported reached held allowed atOnce within
    have since := reached.spendSince 0
    have rows := since.kept.settle_spendOf key reported
    have longer : s.spendOf cfg <+: (s.settle cfg key reported).spendOf cfg := by
      rw [rows]; exact List.prefix_append _ _
    have earlier := held (fun rows since pre => atOnce rows since (pre.trans longer)) (within.prefix longer)
    have heldKey : key ∈ s.runSpend.held.map (·.1) := by
      rcases allowed.2.2.2 with none_ | mem
      · rw [since.kept.cap, capped] at none_; cases none_
      · exact mem
    obtain ⟨amount, found⟩ := lookup_of_key s.runSpend.held key heldKey
    have last : s.spendOf cfg ++ [s.chargedRow key reported] <+: (s.settle cfg key reported).spendOf cfg := by
      rw [rows]; exact List.prefix_refl _
    have within' : s.runSpend.charge key reported ≤ amount + δ :=
      within.last last since.grows.length_le (by rw [← since.kept.held]; exact found)
    exact earlier.settle_last key amount _ reported found (fun cost is => by rw [is]; rfl) within'

/-- Within an invocation, the run spend cap holds, but for one overshoot of each launch that runs
at once: under a cap `c`, when no prefix of the spend log's rows, from the rows the invocation
began with on, leaves more than `m` reservations unsettled, so that at most `m` rounds held a
reservation at once, and every round the invocation settled truly cost what it reported, or
reported no cost, and cost at most the reservation of its key and `δ` (`Spends`), what the run spent stays at most the larger of what it spent as the invocation
began and the cap with `δ` for each of the `m`. A launch under a cap runs only while its round
holds its reservation, so `m` counts the launches that ran at once. -/
theorem Reachable.runSpent_le_held {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (c δ : Cost) (capped : cfg.maxRunSpend = some c)
    (overshoot : 0 ≤ δ) (m : Nat)
    (atOnce : ∀ rows, began.spendOf cfg <+: rows → rows <+: s.spendOf cfg → (unsettled rows).length ≤ m)
    (truth : Nat → Cost) (spends : Spends δ truth (s.spendOf cfg) (began.spendOf cfg).length) :
    s.runSpend.spent ≤ max began.runSpend.spent (c + δ * m) := by
  have since := h.spendSince 0
  have within := ChargedWithin.of_spends overshoot since.kept.settled spends
  exact (h.steps_held c δ capped m atOnce within).spent_le c (by rw [since.beganCap, capped]) overshoot since.unheld

/-! ## With no cap -/

/-- The rows a resume reads of the spend log of a state whose rows are all `charged` rows, with no
cap: the row the run was appending as the invocation ended is a `charged` row too, for a
reservation with no cap appends nothing. -/
theorem read_uncapped {cfg : PipelineConfig} {s : PipelineState} (kept : SpendKept cfg s)
    (uncapped : cfg.maxRunSpend = none) (charges : ∀ row ∈ s.spendOf cfg, ∃ key cost unknown, row = SpendRow.charged key cost unknown)
    {env : PipelineEnv} {appending : Option TaskResult} (cut : s.CutWrites cfg env appending) :
    ∀ row ∈ (s.spendRead cfg env).rows cfg.spendFormat, ∃ key cost unknown, row = SpendRow.charged key cost unknown := by
  rw [spendRead_rows env kept.ended]
  intro row mem
  rcases List.mem_append.mp mem with earlier | last
  · exact charges row earlier
  · rcases cutSpendRow_cases cut with none_ | ⟨one, is, next⟩
    · rw [none_] at last; cases last
    · rw [is, List.mem_singleton] at last
      subst last
      rcases next with ⟨key, need, _, rows⟩ | ⟨key, reported, _, is⟩
      · rw [RunSpend.reserve_uncapped s.runSpend key need (by rw [kept.cap, uncapped])] at rows
        simp [reservedRows] at rows
      · exact ⟨key, _, _, is⟩

/-- With no run spend cap, every row of the spend log is a `charged` row: no round reserves, so no
`reserved` row is appended. -/
theorem Reachable.uncapped_charged {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (uncapped : cfg.maxRunSpend = none) :
    ∀ row ∈ s.spendOf cfg, ∃ key cost unknown, row = SpendRow.charged key cost unknown := by
  let Q : PipelineState → PipelineState → Prop := fun _ s =>
    ∀ row ∈ s.spendOf cfg, ∃ key cost unknown, row = SpendRow.charged key cost unknown
  refine Reachable.spend_induction Q ?_ ?_ ?_ ?_ ?_ h
  · intro row mem
    cases mem
  · intro began ids s env appending taken reached held cut row mem
    have kept := (reached.spendSince 0).kept
    cases taken with
    | true => rw [taken_spendOf] at mem; cases mem
    | false =>
      rw [resume_spendOf] at mem
      have read := read_uncapped kept uncapped held cut
      rcases List.mem_append.mp mem with earlier | charge
      · exact read row earlier
      · obtain ⟨entry, _, rfl⟩ := List.mem_map.mp charge
        exact ⟨entry.1, entry.2, true, rfl⟩
  · intro began ids s t _ held _ spend
    show ∀ row ∈ t.spendOf cfg, _
    rw [spendOf_same spend]
    exact held
  · intro began ids s key need reached held _
    have kept := (reached.spendSince 0).kept
    show ∀ row ∈ (s.reserve cfg key need).spendOf cfg, _
    rw [kept.reserve_spendOf key need,
      RunSpend.reserve_uncapped s.runSpend key need (by rw [kept.cap, uncapped])]
    simp only [reservedRows, List.append_nil]
    exact held
  · intro began ids s key reported reached held _
    have kept := (reached.spendSince 0).kept
    show ∀ row ∈ (s.settle cfg key reported).spendOf cfg, _
    rw [kept.settle_spendOf key reported]
    intro row mem
    rcases List.mem_append.mp mem with earlier | last
    · exact held row earlier
    · rw [List.mem_singleton] at last
      exact ⟨key, _, _, last⟩

/-- With no run spend cap, the spend log leaves no reservation unsettled. -/
theorem Reachable.uncapped_unsettled {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (uncapped : cfg.maxRunSpend = none) :
    unsettled (s.spendOf cfg) = [] :=
  unsettled_charges _ (h.uncapped_charged uncapped)

/-- A resume of an invocation that had no run spend cap, given the cap `cap` or none, counts only
the rounds that ended: the rows it reads are `charged` rows, and it begins having spent what they
charge, with no reservation counted, for a round with no cap reserved nothing, and a launch that
the end of the invocation cut left no row. -/
theorem resume_uncapped {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (uncapped : cfg.maxRunSpend = none) (env : PipelineEnv)
    (appending : Option TaskResult) (cut : s.CutWrites cfg env appending) (cap : Option Cost) :
    (∀ row ∈ (s.spendRead cfg env).rows cfg.spendFormat, ∃ key cost unknown, row = SpendRow.charged key cost unknown)
      ∧ (s.resume { cfg with maxRunSpend := cap } env appending).runSpend
        = { cap := cap, spent := spentOf ((s.spendRead cfg env).rows cfg.spendFormat) } := by
  have read := read_uncapped (h.spendSince 0).kept uncapped (h.uncapped_charged uncapped) cut
  refine ⟨read, ?_⟩
  rw [resume_runSpend]
  have none_ : unsettled ((s.spendRead { cfg with maxRunSpend := cap } env).rows
      ({ cfg with maxRunSpend := cap } : PipelineConfig).spendFormat) = [] := unsettled_charges _ read
  rw [none_]
  simp only [List.map_nil, List.sum_nil, Int.add_zero]
  rfl

/-! ## A resume whose charges were cut -/

/-- Of every resume: when a full disk let only the first `k` of the charges it appends reach the
disk, so that its invocation did not begin, the next resume, which reads the rows it read and those
`k` charges, finds unsettled the reservations whose charges did not reach the disk, and counts what
the first resume would have begun with. -/
theorem resume_cut_charges (cfg : PipelineConfig) (s : PipelineState) (env : PipelineEnv)
    (appending : Option TaskResult) (k : Nat) :
    let rows := (s.spendRead cfg env).rows cfg.spendFormat
    unsettled (rows ++ (chargeUnsettled rows).take k) = (unsettled rows).take ((unsettled rows).length - k)
      ∧ spentOf (rows ++ (chargeUnsettled rows).take k)
          + ((unsettled (rows ++ (chargeUnsettled rows).take k)).map (·.2)).sum
        = (s.resume cfg env appending).runSpend.spent := by
  refine ⟨unsettled_take_charges _ k, ?_⟩
  rw [take_charges_counted _ k, resume_runSpend]

end PipelineState

/-- info: 'Contraagent.PipelineState.Reachable.runSpent_le_held' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.runSpent_le_held

/-- info: 'Contraagent.PipelineState.Reachable.spentOut_final' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.spentOut_final

/-- info: 'Contraagent.PipelineState.resume_uncapped' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.resume_uncapped

/-- info: 'Contraagent.PipelineState.resume_cut_charges' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.resume_cut_charges

end Contraagent
