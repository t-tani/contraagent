import Lean.Data.Json
import Contraagent.Pipeline.Pipeline
import Contraagent.Pipeline.Pipeline.Reachable
import Contraagent.Pipeline.Pipeline.CancelCauses
import Conformance.Queue
import Conformance.Flow
import Conformance.Notices
import Conformance.Emitted
import Conformance.Spend
import Conformance.Run

/-!
# Runs that ran, played on the description of a run

A trace is what a run of `Pipeline.run_async` did, noted while it ran (`tests/lean/run_trace.py`):
each step that `Pipeline/Pipeline.lean` describes as one step of `PipelineState.Reachable`, in the
order the run made them, with what the outside answered in it. A step is a task call of flow code,
a call of the flow driver, a call of the work queue (a pass, a task's end, the give-up), a take of
a task's notices, an emit, a poll, a notice of a person or of flow code, a reservation or a settle
under the run spend cap, a cancel of flow code (`cancel`), or a resume; and the files a test left between two invocations
(`found`), from which the resume that follows is played: no step of the description reaches
them. `runTrace` plays the steps on `PipelineState` through the
functions `Reachable` uses, and returns, after each, what the driver answered, the events the queue
reported, the rows each log gained, the in-flight markers written and removed, what the run spent
and holds under its cap, the rows the cancels log gained when it gained any, and which premises of
`Reachable` the step does not meet; and after the last step of each invocation, the rows of every
log, the markers and the driver's state, each result it gave with the reason of its cancel when it
is one, and the rows of the cancels log (`cancelRows`, apart from the driver's own `cancels`).
`tests/lean/run_trace.py` compares that with what the code's run did and wrote.

A row of a log is written here as the numbers of its fields (`Numbers`), each number as base-200
digits, and the line ends with a byte no other byte of it is, so that a line that is the first
bytes of another is no row (`formatOf`). The bytes are the player's own, not the code's JSON: a
log is compared by the rows its readers read.
-/

namespace Conformance.Pipeline

open Lean (FromJson ToJson Json toJson)
open Contraagent


/-- A value as a list of numbers, and read back from the front of one (`get`), with what follows
it: every value reads back from its numbers, whatever follows them. -/
class Numbers (α : Type) where
  put : α → List Nat
  get : List Nat → Option (α × List Nat)
  get_put : ∀ a rest, get (put a ++ rest) = some (a, rest)

namespace Numbers

instance : Numbers Nat where
  put n := [n]
  get
    | n :: rest => some (n, rest)
    | [] => none
  get_put _ _ := rfl

instance : Numbers Bool where
  put b := [if b then 1 else 0]
  get
    | n :: rest => some (n == 1, rest)
    | [] => none
  get_put b _ := by cases b <;> rfl

def getText : List Nat → Option (String × List Nat)
  | n :: rest => if n ≤ rest.length then some (String.ofList ((rest.take n).map Char.ofNat), rest.drop n) else none
  | [] => none

instance : Numbers String where
  put s := s.length :: s.toList.map Char.toNat
  get := getText
  get_put s rest := by
    have hl : (s.toList.map Char.toNat).length = s.length := by simp [String.length_toList]
    simp only [List.cons_append, getText, List.length_append, hl, show s.length ≤ s.length + rest.length by omega,
      ite_true, List.take_left' hl, List.drop_left' hl]
    simp [List.map_map, Function.comp_def, Char.ofNat_toNat, String.ofList_toList]

def getOption {α : Type} [Numbers α] : List Nat → Option (Option α × List Nat)
  | 0 :: rest => some (none, rest)
  | 1 :: rest => (get rest).map fun (a, r) => (some a, r)
  | _ => none

instance {α : Type} [Numbers α] : Numbers (Option α) where
  put
    | none => [0]
    | some a => 1 :: put a
  get := getOption
  get_put o rest := by
    cases o with
    | none => rfl
    | some a => simp [getOption, get_put]

def getMany {α : Type} [Numbers α] : Nat → List Nat → Option (List α × List Nat)
  | 0, rest => some ([], rest)
  | k + 1, rest =>
    match get rest with
    | some (a, r) => (getMany k r).map fun (as, r) => (a :: as, r)
    | none => none

theorem getMany_put {α : Type} [Numbers α] (l : List α) (rest : List Nat) :
    getMany l.length (l.flatMap put ++ rest) = some (l, rest) := by
  induction l with
  | nil => rfl
  | cons a as ih => simp [getMany, List.flatMap_cons, List.append_assoc, get_put, ih]

def getList {α : Type} [Numbers α] : List Nat → Option (List α × List Nat)
  | n :: rest => getMany n rest
  | [] => none

instance {α : Type} [Numbers α] : Numbers (List α) where
  put l := l.length :: l.flatMap put
  get := getList
  get_put l rest := by simp [getList, getMany_put]

def getPair {α β : Type} [Numbers α] [Numbers β] (ns : List Nat) : Option ((α × β) × List Nat) :=
  match get ns with
  | some (a, r) => (get r).map fun (b, r) => ((a, b), r)
  | none => none

instance {α β : Type} [Numbers α] [Numbers β] : Numbers (α × β) where
  put p := put p.1 ++ put p.2
  get := getPair
  get_put p rest := by simp [getPair, List.append_assoc, get_put]

def getInt : List Nat → Option (Int × List Nat)
  | s :: n :: rest => some (if s = 0 then (n : Int) else -(n : Int), rest)
  | _ => none

instance : Numbers Int where
  put i := [if 0 ≤ i then 0 else 1, i.natAbs]
  get := getInt
  get_put i rest := by
    cases i with
    | ofNat n => simp [getInt]
    | negSucc n => simp [getInt]; omega

/-- A value read through another type it maps onto and back. -/
abbrev via {α β : Type} [Numbers β] (f : α → β) (g : β → α) (h : ∀ a, g (f a) = a) : Numbers α where
  put a := put (f a)
  get r := (get r).map fun (b, r) => (g b, r)
  get_put a rest := by simp [get_put, h]

end Numbers

/-! ## Bytes -/

/-- The digits of a number in base 200, the lowest first, each as a byte from 20. -/
def digits (n : Nat) : List Nat :=
  if n < 200 then [n + 20] else (n % 200 + 20) :: digits (n / 200)
termination_by n
decreasing_by omega

/-- The bytes of a number: its digits, then the byte 3. -/
def numberBytes (n : Nat) : List Nat :=
  digits n ++ [3]

/-- The line of a list of numbers: the bytes of each, then the byte 250, which no other byte of
the line is. -/
def lineOf (ns : List Nat) : Line :=
  (ns.flatMap numberBytes ++ [250]).map UInt8.ofNat

/-- The numbers of a line, read byte by byte: `acc` holds the number read so far, `place` what
its next digit counts. -/
def readNumbers : List UInt8 → Nat → Nat → Option (List Nat)
  | [], _, _ => none
  | b :: rest, acc, place =>
    if b.toNat = 250 then (if rest.isEmpty then some [] else none)
    else if b.toNat = 3 then (readNumbers rest 0 1).map (acc :: ·)
    else if 20 ≤ b.toNat ∧ b.toNat < 220 then readNumbers rest (acc + (b.toNat - 20) * place) (place * 200)
    else none

theorem digits_bound (n : Nat) : ∀ x ∈ digits n, 20 ≤ x ∧ x < 220 := by
  induction n using Nat.strongRecOn with
  | ind n ih =>
    rw [digits]
    split
    · simp; omega
    · intro x hx
      simp at hx
      rcases hx with hx | hx
      · omega
      · exact ih (n / 200) (by omega) x hx

theorem read_digits (n : Nat) : ∀ (acc place : Nat) (rest : List UInt8),
    readNumbers ((digits n ++ [3]).map UInt8.ofNat ++ rest) acc place
      = (readNumbers rest 0 1).map ((acc + n * place) :: ·) := by
  induction n using Nat.strongRecOn with
  | ind n ih =>
    intro acc place rest
    have hs : UInt8.size = 256 := rfl
    rw [digits]
    split
    · rename_i h
      have h1 : (UInt8.ofNat (n + 20)).toNat = n + 20 := UInt8.toNat_ofNat_of_lt' (by omega)
      have h3 : (UInt8.ofNat 3).toNat = 3 := rfl
      simp only [List.cons_append, List.nil_append, List.map_cons, List.map_nil]
      simp only [readNumbers, h1, h3, show ¬ (n + 20 = 250) by omega, show ¬ (n + 20 = 3) by omega,
        show 20 ≤ n + 20 ∧ n + 20 < 220 by omega, show n + 20 - 20 = n by omega, show ¬ ((3 : Nat) = 250) by decide,
        ite_true, ite_false, Option.map_map]
      rfl
    · rename_i h
      have h1 : (UInt8.ofNat (n % 200 + 20)).toNat = n % 200 + 20 := UInt8.toNat_ofNat_of_lt' (by omega)
      have step := ih (n / 200) (by omega) (acc + n % 200 * place) (place * 200) rest
      simp only [List.cons_append, List.map_cons] at step ⊢
      simp only [readNumbers, h1, show ¬ (n % 200 + 20 = 250) by omega, show ¬ (n % 200 + 20 = 3) by omega,
        show 20 ≤ n % 200 + 20 ∧ n % 200 + 20 < 220 by omega, show n % 200 + 20 - 20 = n % 200 by omega,
        ite_true, ite_false, and_self]
      rw [step]
      have hn : n % 200 + 200 * (n / 200) = n := Nat.mod_add_div n 200
      have : acc + n % 200 * place + n / 200 * (place * 200) = acc + n * place := by
        rw [← hn]
        grind
      rw [this]

theorem read_line (ns : List Nat) : readNumbers (lineOf ns) 0 1 = some ns := by
  induction ns with
  | nil => rfl
  | cons n ns ih =>
    show readNumbers (((digits n ++ [3]) ++ ns.flatMap numberBytes ++ [250]).map UInt8.ofNat) 0 1 = _
    rw [List.append_assoc, List.map_append, read_digits]
    have hl : (ns.flatMap numberBytes ++ [250]).map UInt8.ofNat = lineOf ns := rfl
    rw [hl, ih]
    simp

/-- Every byte of a line before its last: below 250, and no newline. -/
theorem body_bytes (ns : List Nat) :
    ∀ b ∈ (ns.flatMap numberBytes).map UInt8.ofNat, b.toNat < 250 ∧ b.toNat ≠ 10 := by
  intro b hb
  simp only [List.mem_map, List.mem_flatMap, numberBytes, List.mem_append, List.mem_singleton] at hb
  obtain ⟨x, ⟨n, _, hx⟩, rfl⟩ := hb
  have hs : UInt8.size = 256 := rfl
  rcases hx with hx | rfl
  · have := digits_bound n x hx
    rw [UInt8.toNat_ofNat_of_lt' (by omega)]
    omega
  · decide

theorem lineOf_split (ns : List Nat) :
    lineOf ns = (ns.flatMap numberBytes).map UInt8.ofNat ++ [250] := by
  simp [lineOf]

theorem not_250 (ns : List Nat) : (250 : UInt8) ∉ (ns.flatMap numberBytes).map UInt8.ofNat := by
  intro h
  have := (body_bytes ns 250 h).1
  revert this
  decide

/-- No line is the first bytes of another: a line ends with the byte 250, which no other byte of
a line is. -/
theorem lineOf_prefix (ms ns : List Nat) (h : lineOf ms <+: lineOf ns) : lineOf ms = lineOf ns := by
  obtain ⟨s, hs⟩ := h
  rcases List.eq_nil_or_concat s with rfl | ⟨l, b, rfl⟩
  · simpa using hs
  · exfalso
    rw [List.concat_eq_append, lineOf_split ns, ← List.append_assoc] at hs
    have hb := (List.append_inj' hs (by simp)).2
    simp at hb
    have hc := congrArg (List.count (250 : UInt8)) hs
    rw [lineOf_split ms] at hc
    simp only [List.count_append, List.count_singleton_self] at hc
    rw [List.count_eq_zero.mpr (not_250 ns), List.count_eq_zero.mpr (not_250 ms)] at hc
    have : 0 < List.count (250 : UInt8) (l ++ [b]) := List.count_pos_iff.mpr (by simp [hb])
    simp only [List.count_append] at this hc
    omega

/-- The format of a row as the player writes it: the numbers of the row (`Numbers`) as a line
(`lineOf`). A line reads as the row whose line it is, and as no row when it is not one. -/
def formatOf (Row : Type) [Numbers Row] : RowFormat Row where
  render row := lineOf (Numbers.put row)
  parse line :=
    match (readNumbers line 0 1).bind fun ns => (Numbers.get ns).map (·.1) with
    | some row => if lineOf (Numbers.put row) = line then some row else none
    | none => none
  plain row := by
    rw [lineOf_split]
    intro h
    simp only [List.mem_append, List.mem_singleton] at h
    rcases h with h | h
    · exact (body_bytes _ _ h).2 rfl
    · revert h; decide
  whole row := by
    have := Numbers.get_put row []
    rw [List.append_nil] at this
    simp [read_line, this]
  cut row line hp hne := by
    split
    · rename_i found _
      split
      · rename_i heq
        exact absurd (heq ▸ lineOf_prefix _ _ (heq ▸ hp)) (heq ▸ hne)
      · rfl
    · rfl


/-! ## The rows of the run's logs -/

instance : Numbers JournalRow :=
  Numbers.via
    (fun r => (r.key, r.ok, r.stop, r.fingerprint, r.fingerprintParts, r.outside, r.outputOfAfter, r.outputOfFile,
      r.notified, r.emittedLife, r.attemptId, r.noticesLife))
    (fun (key, ok, stop, fingerprint, fingerprintParts, outside, outputOfAfter, outputOfFile, notified, emittedLife,
        attemptId, noticesLife) =>
      { key, ok, stop, fingerprint, fingerprintParts, outside, outputOfAfter, outputOfFile, notified, emittedLife,
        attemptId, noticesLife })
    (fun _ => rfl)

def senderCode : NoticeSender → Nat
  | .person => 0
  | .flow => 1

def senderOfCode : Nat → NoticeSender
  | 1 => .flow
  | _ => .person

def pointCode : NoticePoint → Nat
  | .start => 0
  | .resume => 1
  | .turn => 2
  | .final => 3
  | .read => 4

def pointOfCode : Nat → NoticePoint
  | 0 => .start
  | 1 => .resume
  | 2 => .turn
  | 3 => .final
  | _ => .read

def refusalCode : NoticeRefusal → Nat
  | .ended => 0
  | .full => 1
  | .long => 2
  | .reused => 3

def refusalOfCode : Nat → NoticeRefusal
  | 0 => .ended
  | 1 => .full
  | 2 => .long
  | _ => .reused

def noticeCode : NoticeRow → Nat × String × Nat × List Nat × Option Nat × Option (Nat × Nat) × Option String
  | .sent sender text answers id => (0, text, senderCode sender, [], none, answers, id)
  | .handed session point numbers => (1, session, pointCode point, numbers, none, none, none)
  | .refused reason text length answers id => (2, text, refusalCode reason, [], length, answers, id)
  | .closed => (3, "", 0, [], none, none, none)
  | .reopened => (4, "", 0, [], none, none, none)
  | .answered session number => (5, session, number, [], none, none, none)

def noticeOfCode : Nat × String × Nat × List Nat × Option Nat × Option (Nat × Nat) × Option String → NoticeRow
  | (0, text, sender, _, _, answers, id) => .sent (senderOfCode sender) text answers id
  | (1, session, point, numbers, _, _, _) => .handed session (pointOfCode point) numbers
  | (2, text, reason, _, length, answers, id) => .refused (refusalOfCode reason) text length answers id
  | (3, _, _, _, _, _, _) => .closed
  | (5, session, number, _, _, _, _) => .answered session number
  | _ => .reopened

instance : Numbers NoticeRow :=
  Numbers.via noticeCode noticeOfCode fun row => by
    cases row with
    | sent sender _ _ _ => cases sender <;> rfl
    | handed _ point _ => cases point <;> rfl
    | refused reason _ _ _ _ => cases reason <;> rfl
    | closed => rfl
    | reopened => rfl
    | answered _ _ => rfl

def emittedCode : EmittedRow → Nat × Nat × Nat × Nat × String × Option Nat
  | .began life fingerprint => (0, life, 0, 0, fingerprint, none)
  | .emitted life seq attempt session carriedFrom => (1, life, seq, attempt, session, carriedFrom)
  | .ended life count => (2, life, count, 0, "", none)
  | .asked life number attempt session => (3, life, number, attempt, session, none)

def emittedOfCode : Nat × Nat × Nat × Nat × String × Option Nat → EmittedRow
  | (0, life, _, _, fingerprint, _) => .began life fingerprint
  | (1, life, seq, attempt, session, carriedFrom) => .emitted life seq attempt session carriedFrom
  | (3, life, number, attempt, session, _) => .asked life number attempt session
  | (_, life, count, _, _, _) => .ended life count

instance : Numbers EmittedRow :=
  Numbers.via emittedCode emittedOfCode fun row => by cases row <;> rfl

instance : Numbers SpendRow :=
  Numbers.via
    (fun | .reserved key amount => (true, false, key, amount) | .charged key cost unknown => (false, unknown, key, cost))
    (fun (reserved, unknown, key, amount) => if reserved then .reserved key amount else .charged key amount unknown)
    fun row => by cases row <;> rfl

def markCode : Option ArrivalMark → Option (Nat × String × Nat)
  | none => none
  | some (.attempt id) => some (0, id, 0)
  | some (.life n) => some (1, "", n)
  | some (.notice (.ok n)) => some (2, "", n)
  | some (.notice (.error r)) => some (4, "", refusalCode r)
  | some (.deadline n) => some (3, "", n)

def markOfCode : Option (Nat × String × Nat) → Option ArrivalMark
  | none => none
  | some (0, id, _) => some (.attempt id)
  | some (1, _, n) => some (.life n)
  | some (2, _, n) => some (.notice (.ok n))
  | some (4, _, r) => some (.notice (.error (refusalOfCode r)))
  | some (_, _, n) => some (.deadline n)

instance : Numbers ArrivalRow :=
  Numbers.via
    (fun r => (r.call, r.arrivals, r.place, r.item.key, r.item.row, r.item.notice, r.item.ask, r.item.deadline,
      markCode r.mark))
    (fun (call, arrivals, place, key, row, notice, ask, deadline, mark) =>
      { call, arrivals, place, item := { key, row, notice, ask, deadline }, mark := markOfCode mark })
    fun r => by
      rcases r with ⟨_, _, _, ⟨_, _, _, _, _⟩, mark⟩
      rcases mark with _ | (_ | _ | (r | _) | _) <;> try rfl
      cases r <;> rfl

instance : Numbers DeadlineRow :=
  Numbers.via (fun r => (r.call, r.number, r.time)) (fun (call, number, time) => { call, number, time }) fun _ => rfl

instance : Numbers CancelRow :=
  Numbers.via (fun r => (r.key, r.reason, r.cause == .redone))
    (fun (key, reason, redone) => { key, reason, cause := if redone then .redone else .flow })
    fun r => by rcases r with ⟨_, _, cause⟩; cases cause <;> rfl

/-- The formats of the rows of the player's logs. -/
def journalFormat : RowFormat JournalRow := formatOf JournalRow
def noticeFormat : RowFormat NoticeRow := formatOf NoticeRow
def emittedFormat : RowFormat EmittedRow := formatOf EmittedRow
def spendFormat : RowFormat SpendRow := formatOf SpendRow
def arrivalsFormat : RowFormat ArrivalRow := formatOf ArrivalRow
def deadlineFormat : RowFormat DeadlineRow := formatOf DeadlineRow
def cancelFormat : RowFormat CancelRow := formatOf CancelRow

/-! ## A trace as JSON -/

/-- A time box (`TimeBox`), its times in the trace's unit. -/
structure BoxSpec where
  deadlineAt : Int
  deadlineS : Int
  graceS : Int
  slackS : Int
  finishingKinds : List String
  name : Option String
  deriving FromJson

def BoxSpec.box (b : BoxSpec) : TimeBox :=
  { deadlineAt := b.deadlineAt, deadlineS := b.deadlineS, graceS := b.graceS, slackS := b.slackS,
    finishingKinds := b.finishingKinds, name := b.name }

/-- The queue's configuration (`QueueConfig`). -/
structure QueueSpec where
  maxConcurrent : Nat
  timeBox : Option BoxSpec
  retryOn : List String
  throttleOn : List String
  throttleS : Int
  overdueS : Int
  deriving FromJson

/-- What an invocation of the run is built with (`PipelineConfig`): by key, the keys whose kind
emits rows or asks questions, the caps of their emitted rows, of their questions and of the
notices flow code sends them; the run spend cap; the run's deadline by the clock of deadlines, and how
the deadlines are fixed (`deadlineFrom`, a value of `DEADLINE_FROM`, `invocation` when missing). -/
structure ConfigSpec where
  queue : QueueSpec
  emits : List String
  maxEmitted : List (String × Option Nat)
  maxNotices : List (String × Option Nat)
  maxLength : List (String × Option Nat)
  maxRunSpend : Option Int
  maxAsks : Option (List (String × Option Nat)) := none
  runDeadline : Option Int := none
  deadlineFrom : Option String := none
  deriving FromJson

def ConfigSpec.config (c : ConfigSpec) : PipelineConfig where
  queue :=
    { maxConcurrent := max 1 c.queue.maxConcurrent, timeBox := c.queue.timeBox.map BoxSpec.box,
      retryOn := c.queue.retryOn, throttleOn := c.queue.throttleOn, throttleS := c.queue.throttleS,
      overdueS := c.queue.overdueS }
  format := journalFormat
  noticeFormat := noticeFormat
  emittedFormat := emittedFormat
  spendFormat := spendFormat
  arrivalsFormat := arrivalsFormat
  deadlineFormat := deadlineFormat
  cancelFormat := cancelFormat
  emits key := c.emits.contains key
  maxEmitted key := (c.maxEmitted.lookup key).join
  maxNotices key := (c.maxNotices.lookup key).join
  maxLength key := (c.maxLength.lookup key).join
  maxRunSpend := c.maxRunSpend
  runDeadline := c.runDeadline
  deadlineFrom := (DeadlineFrom.all.find? (·.name == c.deadlineFrom.getD "invocation")).getD .invocation
  maxAsks key := ((c.maxAsks.getD []).lookup key).join

structure OriginSpec where
  createdFrom : List String
  givenFrom : List String
  deriving FromJson

/-- A task (`Task`), as the code holds it. -/
structure TaskSpec where
  kind : String
  unit : String
  after : List String
  claims : List String
  timeBoxes : List BoxSpec
  onResume : OnResume
  estimateS : Option Int
  tailS : Option Int
  priority : Int
  attempt : Nat
  id : String
  key : String
  origin : Option OriginSpec
  fingerprint : String
  fingerprintAtStart : Bool
  outside : String
  fingerprintParts : List (String × String)
  cancelUnawaited : Bool
  deriving FromJson

def TaskSpec.task (t : TaskSpec) : Task :=
  { kind := t.kind, unit := t.unit, after := t.after, claims := t.claims, timeBoxes := t.timeBoxes.map BoxSpec.box,
    onResume := t.onResume, estimateS := t.estimateS, tailS := t.tailS, priority := t.priority,
    attempt := t.attempt, id := t.id, key := t.key,
    origin := t.origin.map fun o => { createdFrom := o.createdFrom, givenFrom := o.givenFrom },
    fingerprint := t.fingerprint, fingerprintAtStart := t.fingerprintAtStart, outside := t.outside,
    fingerprintParts := t.fingerprintParts, cancelUnawaited := t.cancelUnawaited }

/-- Why a task was not launched (`DeferralCause`). -/
structure CauseSpec where
  cause : String
  needS : Option Int
  leftS : Option Int
  timeBox : Option String
  deriving FromJson

def CauseSpec.cause' (c : CauseSpec) : DeferralCause :=
  { cause := c.cause, needS := c.needS, leftS := c.leftS, timeBox := c.timeBox }

/-- How a running task ended (`Outcome`), as its runner returned it. -/
structure OutcomeSpec where
  ok : Bool
  stop : String
  cause : Option CauseSpec
  retryable : Bool
  question : Option Nat := none
  deriving FromJson

def OutcomeSpec.outcome (o : OutcomeSpec) : Outcome :=
  { ok := o.ok, stop := o.stop, cause := o.cause.map CauseSpec.cause', retryable := o.retryable,
    question := o.question.getD 0 }

/-- What the runner gives as a task starts, of which the queue takes the fingerprint. -/
structure StartSpec where
  id : String
  fingerprint : String
  outside : String
  fingerprintParts : List (String × String)
  deriving FromJson

/-- What a `ClaimCapacity` answered: of `name`, with `held` running tasks holding it. -/
structure AskedSpec where
  name : String
  held : Nat
  allowed : Nat
  deriving FromJson

/-- What `fingerprint_of` answered a resume. -/
structure PrintSpec where
  kind : String
  unit : String
  key : String
  parts : List (String × String)
  fingerprint : String
  deriving FromJson

/-- The file a task fills in, as the journal records its row: by the task's id. -/
structure FilledSpec where
  id : String
  after : String
  file : String
  deriving FromJson

/-- What the outside answered in one step (`PipelineEnv`), each answer by the task's id, the
kind, the claim name or the key it was asked of. `written`: how the journal row the step
appends reached the disk: `whole`; `line`, all of it but its newline; `part`, its first bytes;
`none`, nothing. -/
structure EnvSpec where
  now : Int
  kindCaps : List (String × Option Nat)
  capacity : List (String × Nat)
  asked : List AskedSpec
  conflicts : List (String × String)
  starting : List StartSpec
  deferral : List (String × CauseSpec)
  estimate : List (String × Option Int)
  finishChance : List (String × Option Nat)
  fingerprints : List PrintSpec
  reads : List (String × Bool)
  filled : List FilledSpec
  task : Option TaskSpec
  written : String
  markerUnread : List String
  arrivalsFail : Bool
  attemptIds : List (String × String)
  beginFails : List String
  beganWritten : List String
  placeFails : List String
  cancelFails : Option (List String) := none
  redoneCancels : Option (List String) := none
  deadlineFails : Option Bool := none
  deriving FromJson

/-- The queue's callbacks as they answered in the step: an answer not noted is the default of
a callback the code has none of. -/
def EnvSpec.queueEnv (e : EnvSpec) : QueueEnv where
  kindCap task := (e.kindCaps.lookup task.kind).join
  capacity name :=
    match e.capacity.lookup name with
    | some n => .number n
    | none =>
      if e.asked.any (·.name == name) then
        .asked fun held => ((e.asked.find? fun a => a.name == name && a.held == held).map (·.allowed)).getD 0
      else .number 1
  conflicts task other := e.conflicts.contains (task.id, other.id)
  skip _ := false
  starting task :=
    match e.starting.find? (·.id == task.id) with
    | some given =>
      { task with fingerprint := given.fingerprint, outside := given.outside, fingerprintParts := given.fingerprintParts }
    | none => task
  deferral task := (e.deferral.lookup task.id).map fun cause => { cause := cause.cause' }
  estimate task := (e.estimate.lookup task.id).join
  finishChance task _ _ := (e.finishChance.lookup task.id).join
  followUp _ := []
  fuel := 100000

/-- Bytes enough for any row: an append that reaches the disk whole. -/
def wholeBytes : Nat := 1000000000

def EnvSpec.env (e : EnvSpec) (written : Nat) : PipelineEnv where
  queue := e.queueEnv
  now := e.now
  fingerprintOf kind unit key parts :=
    ((e.fingerprints.find? fun p => p.kind == kind && p.unit == unit && p.key == key && p.parts == parts).map
      (·.fingerprint)).getD ""
  reads task := (e.reads.lookup task.id).getD true
  filledAfter task := ((e.filled.find? (·.id == task.id)).map (·.after)).getD ""
  filledFile task := ((e.filled.find? (·.id == task.id)).map (·.file)).getD ""
  task := (e.task.map TaskSpec.task).getD { kind := "", unit := "", id := "", key := "" }
  written := written
  markerUnread key := e.markerUnread.contains key
  arrivalsFail := e.arrivalsFail
  attemptId result := (e.attemptIds.lookup result.task.id).getD ""
  beginFails key := e.beginFails.contains key
  beganWritten key := e.beganWritten.contains key
  placeFails key := e.placeFails.contains key
  cancelFails key := (e.cancelFails.getD []).contains key
  deadlineFails := e.deadlineFails.getD false
  cancelCause key := if (e.redoneCancels.getD []).contains key then .redone else .flow

/-- What a task call names of its kind (`Declaration`). -/
structure DeclSpec where
  kind : String
  python : Bool
  outputName : Option String
  outputOf : Option (String × String)
  deriving FromJson

def DeclSpec.decl (d : DeclSpec) : Declaration :=
  { kind := d.kind, python := d.python, outputName := d.outputName, outputOf := d.outputOf }

/-- A result of a running task (the one whose journal row a power loss cut). -/
structure ResultSpec where
  id : String
  outcome : OutcomeSpec
  deriving FromJson

/-! ## A run's files as a test left them -/

/-- A log as a reader finds it: its rows, as JSON, and what follows its last newline: none, a
row whole but for its newline (`whole`), or the first bytes of a row or of a line that is none. -/
structure TailSpec where
  row : Option Json
  whole : Bool
  deriving FromJson

structure FoundLog where
  rows : List Json
  tail : Option TailSpec
  deriving FromJson

/-- The files of a run directory as the code found them as a resume began, when a test changed
them after the earlier invocation ended (a write it cut, a row it removed or added). -/
structure FoundSpec where
  journal : FoundLog
  notices : List (String × FoundLog)
  emitted : List (String × FoundLog)
  spend : FoundLog
  arrivals : FoundLog
  inflight : List (String × Nat)
  cancels : Option FoundLog := none
  deriving FromJson

/-- A ticket of a notice of flow code as JSON: its number, or its refusal; null while the run holds
the notice. -/
def ticketJson : Option NoticeTicket → Json
  | some (.ok n) => toJson n
  | some (.error reason) => toJson (Conformance.Notices.refusalName reason)
  | none => Json.null

/-- What became of a notice of flow code as JSON: `handed`, `untaken`, or its refusal; null while
no outcome is decided. -/
def outcomeJson : Option NoticeOutcome → Json
  | some .handed => toJson "handed"
  | some .untaken => toJson "untaken"
  | some (.refused reason) => toJson (Conformance.Notices.refusalName reason)
  | none => Json.null

def strAt (items : Array Json) (i : Nat) : Option String :=
  (items[i]?).bind fun j => j.getStr?.toOption

def natAt (items : Array Json) (i : Nat) : Option Nat :=
  (items[i]?).bind fun j => j.getNat?.toOption

/-- The question an answer names, `[life, number]`, at place `i`; none when it is missing or null. -/
def questionAt (items : Array Json) (i : Nat) : Option (Nat × Nat) :=
  (items[i]?).bind fun j => (FromJson.fromJson? j : Except String (Nat × Nat)).toOption

/-- The id a row of a notice with an id ends with, `{"id": id}`; none when it ends with none. -/
def idAt (items : Array Json) : Option String :=
  items.back?.bind fun j => (j.getObjValAs? String "id").toOption

def noticeOfJson (j : Json) : Option NoticeRow :=
  match j.getArr? with
  | .error _ => none
  | .ok items =>
    match strAt items 0 with
    | some "sent" => (strAt items 1).map fun text =>
      .sent (if strAt items 2 == some "flow" then .flow else .person) text (questionAt items 3) (idAt items)
    | some "handed" =>
      match strAt items 1, strAt items 2, (items[3]?).bind fun j => (FromJson.fromJson? j : Except String (List Nat)).toOption with
      | some session, some point, some numbers => some (.handed session (Conformance.Notices.pointOf point) numbers)
      | _, _, _ => none
    | some "refused" =>
      let reason : NoticeRefusal := match strAt items 1 with
        | some "ended" => .ended | some "full" => .full | some "reused" => .reused | _ => .long
      (strAt items 2).map fun text => .refused reason text (natAt items 3) (questionAt items 4) (idAt items)
    | some "closed" => some .closed
    | some "reopened" => some .reopened
    | some "answered" =>
      match strAt items 1, natAt items 2 with
      | some session, some number => some (.answered session number)
      | _, _ => none
    | _ => none

/-- An emitted row as the code writes it on a line: `emitted` with the life it came from as a sixth
item when a carry copied it. -/
def emittedOfJson (j : Json) : Option EmittedRow :=
  match j.getArr? with
  | .error _ => none
  | .ok items =>
    match strAt items 0, natAt items 1 with
    | some "began", some life => some (.began life ((strAt items 2).getD ""))
    | some "emitted", some life =>
      match natAt items 2, natAt items 3, strAt items 4 with
      | some seq, some attempt, some session => some (.emitted life seq attempt session (natAt items 5))
      | _, _, _ => none
    | some "ended", some life => (natAt items 2).map (.ended life)
    | some "asked", some life =>
      match natAt items 2, natAt items 3, strAt items 4 with
      | some number, some attempt, some session => some (.asked life number attempt session)
      | _, _, _ => none
    | _, _ => none

def spendOfJson (j : Json) : Option SpendRow :=
  match (j.getObjValAs? String "key").toOption, (j.getObjValAs? Int "reserved").toOption,
      (j.getObjValAs? Int "charged").toOption with
  | some key, some amount, _ => some (.reserved key amount)
  | some key, none, some cost => some (.charged key cost (((j.getObjValAs? Bool "unknown").toOption).getD false))
  | _, _, _ => none

def arrivalOfJson (j : Json) : Option ArrivalRow :=
  match j.getArr? with
  | .error _ => none
  | .ok items =>
    match strAt items 0, natAt items 1, natAt items 2, items[3]? with
    | some call, some arrivals, some place, some item =>
      match (item.getObjValAs? String "key").toOption with
      | some key =>
        some { call := call, arrivals := arrivals, place := place,
               item := { key := key, row := (item.getObjValAs? Nat "row").toOption,
                         notice := (item.getObjValAs? Nat "notice").toOption },
               mark := (items[4]?).bind Conformance.Flow.markOfJson }
      | none => none
    | _, _, _, _ => none

structure JournalSpec where
  key : String
  ok : Bool
  stop : String
  fingerprint : String
  fingerprintParts : List (String × String)
  outside : String
  outputOfAfter : String
  outputOfFile : String
  notified : Bool
  emittedLife : Option Nat
  attemptId : String
  noticesLife : Option Nat := none
  deriving FromJson

def cancelOfJson (j : Json) : Option CancelRow :=
  match (j.getObjValAs? String "key").toOption, (j.getObjValAs? String "reason").toOption,
      (j.getObjValAs? String "cause").toOption with
  | some key, some reason, some name =>
    (CancelCause.all.find? (·.name == name)).map fun cause => { key, reason, cause }
  | _, _, _ => none

def journalOfJson (j : Json) : Option JournalRow :=
  (FromJson.fromJson? j : Except String JournalSpec).toOption.map fun r =>
    { key := r.key, ok := r.ok, stop := r.stop, fingerprint := r.fingerprint, fingerprintParts := r.fingerprintParts,
      outside := r.outside, outputOfAfter := r.outputOfAfter, outputOfFile := r.outputOfFile, notified := r.notified,
      emittedLife := r.emittedLife, attemptId := r.attemptId, noticesLife := r.noticesLife }

/-- A log of the rows a reader found, with the bytes that follow its last newline: a row whole but
for its newline, the first byte of a row, or a byte that begins no row. -/
def foundLog {Row : Type} (format : RowFormat Row) (decode : Json → Option Row) (found : FoundLog) : Log :=
  { lines := (found.rows.filterMap decode).map format.render,
    tail := match found.tail with
      | none => []
      | some t =>
        match t.row.bind decode with
        | some row => if t.whole then format.render row else (format.render row).take 1
        | none => [1] }

/-- The run with the files a test left (`FoundSpec`): no step of the description reaches it. -/
def withFound (cfg : PipelineConfig) (s : PipelineState) (f : FoundSpec) : PipelineState :=
  { s with
    journal := foundLog cfg.format journalOfJson f.journal
    notices := f.notices.map fun entry => (entry.1, foundLog cfg.noticeFormat noticeOfJson entry.2)
    emitted := f.emitted.map fun entry => (entry.1, foundLog cfg.emittedFormat emittedOfJson entry.2)
    spend := foundLog cfg.spendFormat spendOfJson f.spend
    arrivals := foundLog cfg.arrivalsFormat arrivalOfJson f.arrivals
    cancels := { s.cancels with log := (f.cancels.map (foundLog cfg.cancelFormat cancelOfJson)).getD s.cancels.log }
    inflight := f.inflight }

/-- One step. `op` names it, and the fields it reads: `call` (a task call: with `decl`, `unit`,
`asked`, `after` and `params`, what the call gives that the description leaves out, empty when it is
missing; the task in `env.task`, none for a call that gives a task the graph holds), a call of the driver (`create`, `wait`,
`give`, `cancelled`, `ended`, `closeStuck`, `endStuck`, `cancelRest`, `closeRest`, `iterate`,
`nextRow`, `closeRows`, `arrivals`, `addSource`, `nextArrival`, `closeArrivals`, `started`, with
the fields `Conformance.Flow.Op` names), a call of the queue (`pass`, `done` with `id`, `outcome` and
`waitS`, `giveUp`), a step of a running task (`take` with `key`, `session` and `point`; `ask`;
`emit` with `key`, `attempt` and `session`; `poll` with `key`; `reserve` with `key` and `need`;
`settle` with `key` and `cost`, what the round reported, null when its cost is not known; `question` with `key`, `attempt`, `session` and `same`, the
numbers of the questions of the life that have the value of the one asked; `pollAsk` with `key`
and `written`, whether the answer with no value it sends was written, true when it is missing;
`handAnswer` with `key`, `session`, `life`, the life of the emitted rows the question was asked in,
0 when it is missing, and `question`), a notice (`person` and `notify`, with `key` and `text`, and of
`notify` `id`, the id flow code gave the notice, none when it is missing or null; a notice with an
id answers its ticket, its number or its refusal, null while the run holds it; `notifyFailed`, a
notice whose append failed), a wait of flow code for the outcome of a notice (`awaitOutcome`, with
`call` and `handle`, the notice's place among those flow code sent in the invocation; it answers the
outcome when the wait ends at once, null when it waits), the run's read of a notices log at the
queue's poll (`readNotices`, with `key`), an
answer of flow code (`answer`, with `key`, `question` and `text`; `answerFailed`, one the run could
not send), the close of the questions the waiting tasks wait for (`closeAsked`, with `flag`: a
callback is ready, the time `env.now`, and `lost`: the keys whose answer with no value could not be
written, none when it is missing; it answers the questions it closed, each `[key, number]`), a call
of the driver about the
questions (`iterateAsks` with `call` and `key`, `nextAsk` and `closeAsks` with `asks`, the id of an
`Asks`, and `call` for a read), a cancel of flow code (`cancel`, with `key` and `reason`, `unawaited`
when it is missing; it answers `recorded`, `late` or `failed`, and its row is not written when
`env.cancelFails` names the key; `stopping` once the run stops), the stop of the run (`stop`), a
time box flow code enters (`deadline`, with `call`, `seconds`, null for the run's box, and `within`, the
deadline of the box the code is in, the clock reading `env.now`; it answers the box's deadline, or null
when it made none, as when `env.deadlineFails`), a reading of the clock
(`clock`, at `env.now`), the give of the deadlines the records name (`dueRecorded`), or `resume` (with
`config`, the configuration of the new invocation, and `appending`). -/
structure StepSpec where
  op : String
  env : EnvSpec
  call : Option String
  decl : Option DeclSpec
  unit : String
  asked : Option String
  after : List String
  parent : Option String
  key : String
  stop : String
  how : String
  flag : Bool
  rows : Option Nat
  arrivals : Option Nat
  sources : List Conformance.Flow.SourceSpec
  source : Option Conformance.Flow.SourceSpec
  id : Option String := none
  outcome : Option OutcomeSpec
  waitS : Int
  session : String
  point : String
  attempt : Nat
  text : String
  need : Option Int
  cost : Option Int := none
  appending : Option ResultSpec
  config : Option ConfigSpec
  found : Option FoundSpec
  same : Option (List Nat) := none
  question : Option Nat := none
  life : Option Nat := none
  written : Option Bool := none
  lost : Option (List String) := none
  asks : Option Nat := none
  handle : Option Nat := none
  reason : Option String := none
  seconds : Option Int := none
  within : Option Int := none
  params : Option String := none
  deriving FromJson

structure TraceSpec where
  test : String
  config : ConfigSpec
  steps : List StepSpec
  deriving FromJson

/-! ## Playing a step -/

/-- A run under way: the configuration of its current invocation, and its state. -/
structure Play where
  cfg : PipelineConfig
  state : PipelineState

/-- The flow call of a path's id. -/
def pathOf (id : Option String) : Option FlowCallPath :=
  id.map Conformance.Flow.path

def refusalName : GraphRefusal → String
  | .twoFlowCalls _ => "two_flow_calls"
  | .keyUsedTwice => "key_used_twice"
  | .sameLayout _ => "same_layout"
  | .outside => "outside"
  | .oneWriter _ => "one_writer"
  | .filledBefore _ => "filled_before"
  | .calledOtherwise _ => "called_otherwise"

/-- The running entry of the task of `id`. -/
def runningOf (s : PipelineState) (id : String) : Option QueueEntry :=
  s.queue.running.find? (·.task.id == id)

/-- What a step does to a run: the state after it, what the driver answered, and the premises
of the step that `PipelineState.Reachable` takes and the step does not meet. -/
structure Played where
  state : PipelineState
  answer : Json := Json.null
  premises : List String := []

/-- A call of the driver, given the driver it takes the run's to. -/
def driven (p : Play) (env : PipelineEnv) (driver : FlowDriverState) (answer : Json) (premises : List String := []) :
    Played :=
  { state := p.state.drive p.cfg env driver, answer := answer, premises := premises }

/-- The premises of a step of a running task (`take`, `ask`, `emit`, `poll`, `question`, `pollAsk`,
`handAnswer`): its task runs and has what it needs to start. -/
def runningPremises (p : Play) (key : Key) : List String :=
  (if p.state.runs key then [] else ["the task does not run"])
    ++ (if p.state.unbegun p.cfg key then ["the task's life of emitted rows did not begin"] else [])

/-- The premises of a poll of the task of `key`: it runs or its attempt goes on, and its life of
emitted rows began. -/
def polledPremises (p : Play) (key : Key) : List String :=
  (if p.state.runs key || p.state.goesOn key then [] else ["the task neither runs nor waits for an answer"])
    ++ (if p.state.unbegun p.cfg key then ["the task's life of emitted rows did not begin"] else [])

/-- Whether the runner's outcome `asked` with question `number` of the task of `key` keeps its
promise (`StopsAsked`): of the life that began in the invocation and goes on, a question it holds. -/
def stopsAsked (s : PipelineState) (cfg : PipelineConfig) (key : Key) (number : Nat) : Bool :=
  match s.lifeOf cfg key with
  | none => false
  | some life =>
    !Emitted.complete life (s.emittedOf cfg key)
      && decide (number < (Emitted.asksOf life (s.emittedOf cfg key)).length)

/-- Whether flow code may add `source` to an `Arrivals` (`PipelineState.Sourced`): a result or the
questions of a task the graph holds, an outcome of a notice flow code sent such a task in the
invocation, or any `EmittedRows` and any deadline. -/
def sourced (s : PipelineState) (inGraph : Key → Bool) : ArrivalSource → Bool
  | .rows _ => true
  | .result key => inGraph key
  | .outcome key place => inGraph key && decide (place < (s.notesTo key).length)
  | .asks key => inGraph key
  | .deadline _ _ => true

/-- Play one step with the outside's answers `env`. -/
def playStep (p : Play) (step : StepSpec) (env : PipelineEnv) : Played :=
  let s := p.state
  let cfg := p.cfg
  let call := pathOf step.call
  let inGraph := fun (key : Key) => s.graph.nodes.any (·.key == key)
  match step.op with
  | "call" =>
    match step.decl with
    | none => { state := s, premises := ["a task call with no declaration"] }
    | some decl =>
      let d := decl.decl
      let params := step.params.getD ""
      let graphed := s.graphCall call d step.unit step.asked step.after params
      let answer := match graphed.2 with
        | .ok node => Json.mkObj [("key", toJson node.key), ("after", toJson node.after)]
        | .error why => Json.mkObj [("refused", toJson (refusalName why))]
      let premises := match graphed.2, s.createdBy call d step.unit step.asked step.after params, step.env.task with
        | .ok node, some _, some _ => if env.task.graphPart == node.task env.task.id then [] else ["the task is not the graph's"]
        | .ok _, some _, none => ["the code made no task of a call the graph creates a task for"]
        | .ok _, none, some _ => ["the code made a task of a call that gives a task the graph holds"]
        | .ok _, none, none => []
        | .error _, _, some _ => ["the graph refuses a call the code took"]
        | .error _, _, none => []
      { state := s.taskCall cfg env call d step.unit step.asked step.after params, answer := answer, premises := premises }
  | "create" =>
    match pathOf step.parent with
    | none =>
      let (driver, made) := s.driver.create none
      driven p env driver (toJson made.id)
    | some up =>
      let (driver, made) := s.driver.create (some up)
      driven p env driver (toJson made.id) (if (s.driver.callOf up).isSome then [] else ["no such parent"])
  | "wait" =>
    let (driver, atOnce) := s.driver.wait call step.key
    driven p env driver (toJson atOnce) (if inGraph step.key then [] else ["a wait for a task the graph does not hold"])
  | "give" =>
    let (driver, key) := s.driver.give
    driven p env driver (match key with | some k => toJson k | none => Json.null)
  | "cancelled" => driven p env (s.driver.cancelled (call.getD [])) Json.null
  | "ended" =>
    let (driver, ended) := s.driver.ended (call.getD []) (Conformance.Flow.how step.how)
    driven p env driver (match ended with | some st => toJson (Conformance.Flow.state st) | none => Json.null)
  | "closeStuck" =>
    let (driver, closed) := s.driver.closeStuck step.flag
    driven p env driver (toJson closed)
  | "endStuck" => driven p env (s.driver.endStuck step.flag) Json.null
  | "cancelRest" => driven p env s.driver.cancelRest Json.null
  | "closeRest" => driven p env s.driver.closeRest Json.null
  | "iterate" =>
    let (driver, id) := s.driver.iterate (call.getD []) step.key
    driven p env driver (toJson id) (if inGraph step.key then [] else ["a read of a task the graph does not hold"])
  | "nextRow" =>
    let id := step.rows.getD 0
    let (driver, got) := s.driver.nextRow (Conformance.Flow.reader s.driver call id) id
    driven p env driver (Conformance.Flow.nextRow got)
  | "closeRows" => driven p env (s.driver.closeRows (step.rows.getD 0)) Json.null
  | "arrivals" =>
    let here := call.getD []
    let sources := step.sources.map Conformance.Flow.SourceSpec.source
    let (driver, id) := s.driver.arrivals here (s.recordFor here) (s.marksFor here) sources
    let premises := if sources.all (sourced s inGraph) then []
      else ["a source of a task the graph does not hold, or of a notice flow code did not send"]
    driven p env driver (match id with | some i => toJson i | none => Json.null) premises
  | "addSource" =>
    let source := (step.source.map Conformance.Flow.SourceSpec.source).getD (.result "")
    let premises := if sourced s inGraph source then []
      else ["a source of a task the graph does not hold, or of a notice flow code did not send"]
    driven p env (s.driver.addSource (step.arrivals.getD 0) source) Json.null premises
  | "nextArrival" =>
    let id := step.arrivals.getD 0
    let reader := call.getD (((s.driver.arrivalsOf id).map (·.call)).getD [])
    let (driver, got) := s.driver.nextArrival (s.arrivalsEnv cfg) reader id
    driven p env driver (Conformance.Flow.nextArrival got)
  | "closeArrivals" => driven p env (s.driver.closeArrivals (step.arrivals.getD 0)) Json.null
  | "started" =>
    driven p env (s.driver.started step.key) Json.null
      (if startedOf s.queue.log step.key then [] else ["the queue's log tells of no start of the task"])
  | "pass" =>
    { state := s.withQueue cfg env (Contraagent.pass cfg.queue (s.queueEnv cfg env) env.now s.queue) }
  | "giveUp" => { state := s.withQueue cfg env (Contraagent.giveUp (s.queueEnv cfg env) s.queue) }
  | "done" =>
    let outcome := (step.outcome.map OutcomeSpec.outcome).getD { ok := false, stop := Stop.error }
    let entry := runningOf s (step.id.getD "")
    let premises :=
      (if entry.isNone then ["no running task of the id"] else [])
      ++ (if outcome.stop == Stop.duplicateKey || outcome.stop == Stop.skipped then ["the runner returned a stop of the queue's own"] else [])
      ++ (if (outcome.ok || outcome.stop == Stop.cancelled) && cfg.queue.retryOn.contains outcome.stop then
          ["an ok or cancelled outcome with a stop the queue retries"] else [])
      ++ (match entry with
          | some e =>
            (if s.unbegun cfg e.task.key && !(outcome.ok == false && outcome.stop == Stop.launchFailed
                && outcome.cause.isNone && outcome.retryable) then
              ["a task whose life of emitted rows did not begin ends otherwise than launch_failed"] else [])
            ++ (if s.runSpend.held.any (·.1 == e.task.key) then ["the task holds a reservation as it ends"] else [])
            ++ (if outcome.stop == Stop.asked && !stopsAsked s cfg e.task.key outcome.question then
              ["a task stops asked with a question its life does not hold open"] else [])
          | none => [])
    { state := s.withQueue cfg env (Contraagent.done cfg.queue (s.queueEnv cfg env) env.now s.queue (step.id.getD "") outcome step.waitS),
      premises := premises }
  | "take" =>
    { state := s.withNotices cfg step.key fun log => (Notices.take step.session (Conformance.Notices.pointOf step.point) log).1,
      premises := runningPremises p step.key }
  | "ask" =>
    { state := s.withNotices cfg step.key fun log => (Notices.ask step.session log).1,
      premises := runningPremises p step.key }
  | "emit" =>
    { state := s.withEmitted cfg step.key fun log => (Emitted.emit (cfg.maxEmitted step.key) step.attempt step.session log).1,
      premises := runningPremises p step.key }
  | "poll" => { state := s.poll cfg step.key, premises := polledPremises p step.key }
  | "reserve" =>
    let premises := runningPremises p step.key
      ++ (if s.runSpend.held.any (·.1 == step.key) then ["the task holds a reservation"] else [])
      ++ (if step.need.any (· < 0) then ["a need below 0"] else [])
    { state := s.reserve cfg step.key step.need, premises := premises }
  | "settle" =>
    let premises := runningPremises p step.key
      ++ (if step.cost.any (· < 0) then ["a cost below 0"] else [])
      ++ (if s.runSpend.cap.isSome && !s.runSpend.held.any (·.1 == step.key) then ["a settle of no reservation"] else [])
    { state := s.settle cfg step.key step.cost, premises := premises }
  | "person" =>
    { state := s.withNotices cfg step.key fun log => (Notices.send .person step.text none none log).1 }
  | "notify" =>
    let state := s.notify cfg step.key step.id step.text
    { state := state,
      answer := if step.id.isSome then ticketJson ((state.notes.getLast?).bind (·.ticket)) else Json.null }
  | "notifyFailed" => { state := s.notifyFailed }
  | "awaitOutcome" =>
    let i := step.handle.getD 0
    match s.notes[i]? with
    | none => { state := s, premises := ["a wait for the outcome of a notice flow code did not send"] }
    | some note =>
      let (driver, _) := s.driver.awaitOutcome call i note.key (s.knownOutcome cfg i).isSome
      driven p env driver (outcomeJson (s.knownOutcome cfg i))
        (if inGraph note.key then [] else ["a notice to a task the graph does not hold"])
  | "readNotices" => { state := s.readNotices cfg step.key }
  | "deadline" =>
    let state := s.deadline cfg env (call.getD []) step.seconds step.within
    { state := state,
      answer := if state.driver.deadlines.length > s.driver.deadlines.length then
        toJson ((state.driver.deadlines.getLast?).map (·.time)) else Json.null }
  | "clock" => driven p env (s.driver.tick env.now) Json.null
  | "dueRecorded" => driven p env s.driver.dueRecorded Json.null
  | "question" =>
    let same := step.same.getD []
    let asked := Emitted.ask (cfg.maxAsks step.key) step.attempt step.session same.contains (s.emittedOf cfg step.key)
    { state := s.withEmitted cfg step.key fun log => (Emitted.ask (cfg.maxAsks step.key) step.attempt step.session
        same.contains log).1,
      answer := match asked.2 with
        | .ok number => toJson number
        | .error refusal => toJson (Conformance.Emitted.refusalName refusal),
      premises := runningPremises p step.key }
  | "pollAsk" => { state := s.pollAsk cfg step.key (step.written.getD true), premises := polledPremises p step.key }
  | "handAnswer" =>
    let handed := Notices.handAnswer step.session (step.life.getD 0) (step.question.getD 0) (s.noticesOf cfg step.key)
    { state := s.withNotices cfg step.key fun log =>
        (Notices.handAnswer step.session (step.life.getD 0) (step.question.getD 0) log).1,
      answer := match handed.2 with | some n => toJson n | none => Json.null,
      premises := runningPremises p step.key }
  | "answer" =>
    { state := s.answer cfg step.key (step.question.getD 0) step.text,
      answer := toJson (s.driver.answer step.key (step.question.getD 0)).2 }
  | "answerFailed" => { state := s.answerFailed }
  | "closeAsked" =>
    { state := s.closeAsked cfg env step.flag env.now (step.lost.getD []),
      answer := Json.arr (((if s.closes cfg env step.flag env.now then PipelineState.awaited s.queue else []).map fun q =>
        Json.arr #[toJson q.1, toJson q.2]).toArray) }
  | "iterateAsks" =>
    let (driver, id) := s.driver.iterateAsks (call.getD []) step.key
    driven p env driver (toJson id) (if inGraph step.key then [] else ["a read of a task the graph does not hold"])
  | "nextAsk" =>
    let id := step.asks.getD 0
    let reader := call.getD (((s.driver.asksMade.find? (·.id == id)).map (·.call)).getD [])
    let (driver, got) := s.driver.nextAsk reader id
    driven p env driver (Conformance.Flow.nextRow got)
  | "closeAsks" => driven p env (s.driver.closeAsks (step.asks.getD 0)) Json.null
  | "found" =>
    match step.found with
    | some f => { state := withFound cfg s f, premises := [] }
    | none => { state := s, premises := ["found no files"] }
  | "resume" =>
    let next := (step.config.map ConfigSpec.config).getD cfg
    let appending := step.appending.bind fun r =>
      (runningOf s r.id).map fun e =>
        ({ task := e.task, ok := r.outcome.ok, stop := r.outcome.stop, cause := r.outcome.cause.map CauseSpec.cause',
           retryable := r.outcome.retryable } : TaskResult)
    let premises := if step.appending.isSome && appending.isNone then ["the result a power loss cut is of no running task"] else []
    { state := s.resume next env appending, premises := premises }
  | "stop" => { state := s.stop }
  | "attach" => { state := s.attach cfg env }
  | "cancel" =>
    let (state, reply) := s.cancelTask cfg env step.key (step.reason.getD unawaitedReason) (env.cancelCause step.key)
    { state := state,
      answer := toJson (match reply with
        | .recorded => if state.cancelKept cfg step.key then "kept" else "recorded"
        | .late => "late" | .stopping => "stopping" | .failed => "failed"),
      premises := if inGraph step.key then [] else ["a cancel of a task the graph does not hold"] }
  | op => { state := s, premises := [s!"no step {op}"] }

/-- Play one step: with the journal row it appends written as `env.written` says, its bytes worked
out on the row the step appends when it is written whole. -/
def play (p : Play) (step : StepSpec) : Played :=
  let whole := playStep p step (step.env.env wholeBytes)
  match step.env.written with
  | "none" => playStep p step (step.env.env 0)
  | "part" => playStep p step (step.env.env 1)
  | "line" =>
    match (journalRows p.cfg.format whole.state.journal).getLast? with
    | some row => playStep p step (step.env.env ((p.state.journal.data [p.cfg.format.render row]).length - 1))
    | none => whole
  | _ => whole

/-! ## What the player reports -/

def journalJson (r : JournalRow) : Json :=
  Json.mkObj
    [("key", toJson r.key), ("ok", toJson r.ok), ("stop", toJson r.stop), ("fingerprint", toJson r.fingerprint),
     ("fingerprintParts", toJson r.fingerprintParts), ("outside", toJson r.outside),
     ("outputOfAfter", toJson r.outputOfAfter), ("outputOfFile", toJson r.outputOfFile),
     ("notified", toJson r.notified), ("emittedLife", toJson r.emittedLife), ("attemptId", toJson r.attemptId),
     ("noticesLife", toJson r.noticesLife)]

def cancelJson (r : CancelRow) : Json :=
  Json.arr #[toJson r.key, toJson r.reason, toJson r.cause.name]

/-- A result the driver gave the flow code: its key and its stop, and the reason of the cancel when
it is one. -/
def givenJson (r : FlowResult) : Json :=
  match r.reason with
  | some reason => Json.arr #[toJson r.key, toJson r.stop, toJson reason]
  | none => Json.arr #[toJson r.key, toJson r.stop]

def arrivalJson (r : ArrivalRow) : Json :=
  Json.arr #[toJson r.call, toJson r.arrivals, toJson r.place, Conformance.Flow.itemJson r.item,
    Conformance.Flow.markJson r.mark]

/-- The rows that a list of rows that grows at its end gained. -/
def gained {α : Type} (before after : List α) : List α :=
  after.drop before.length

/-- The logs held by key that gained rows, each with the rows it gained, as JSON. -/
def keyedGained {α : Type} (keys : List Key) (rowsOf : PipelineState → Key → List α) (shown : α → Json)
    (before after : PipelineState) : Json :=
  Json.arr ((keys.eraseDups.filterMap fun key =>
    let rows := gained (rowsOf before key) (rowsOf after key)
    if rows.isEmpty then none else some (Json.arr #[toJson key, Json.arr (rows.map shown).toArray])).toArray)

def heldJson (held : List (Key × Cost)) : Json :=
  Json.arr (held.map fun h => Json.arr #[toJson h.1, toJson h.2]).toArray

/-- What a step reports: what the driver answered, the events the queue reported, the rows each
log gained, the markers written (with the place each holds) and removed, what the run spent and
holds under its cap, and the premises the step does not meet. -/
def stepJson (cfg : PipelineConfig) (before : PipelineState) (played : Played) : Json :=
  let after := played.state
  let events := if after.queue.log.length ≥ before.queue.log.length then addedEvents before.queue after.queue
    else after.queue.log.reverse
  let written := after.inflight.filter fun m => !before.inflight.contains m
  let removed := (before.inflight.map (·.1)).filter fun key => !(after.inflight.map (·.1)).contains key
  let cancels := gained (before.cancelRows cfg) (after.cancelRows cfg)
  Json.mkObj <|
    [("answer", played.answer),
     ("events", Json.arr (events.map Conformance.eventJson).toArray),
     ("journal", Json.arr ((gained (journalRows cfg.format before.journal) (journalRows cfg.format after.journal)).map
        journalJson).toArray),
     ("notices", keyedGained (after.notices.map (·.1)) (fun s key => s.noticesOf cfg key) Conformance.Notices.rowJson
        before after),
     ("emitted", keyedGained (after.emitted.map (·.1)) (fun s key => s.emittedOf cfg key) Conformance.Emitted.rowJson
        before after),
     ("spend", Json.arr ((gained (before.spendOf cfg) (after.spendOf cfg)).map Conformance.Spend.rowJson).toArray),
     ("arrivals", Json.arr ((gained (before.arrivals.rows cfg.arrivalsFormat) (after.arrivals.rows cfg.arrivalsFormat)).map
        arrivalJson).toArray),
     ("marked", Json.arr (written.map fun m => Json.arr #[toJson m.1, toJson m.2]).toArray),
     ("unmarked", toJson removed),
     ("spent", toJson after.runSpend.spent), ("held", heldJson after.runSpend.held),
     ("premises", toJson played.premises)]
      ++ (if cancels.isEmpty then [] else [("cancels", Json.arr (cancels.map cancelJson).toArray)])

def emittedRowsJson (rows : EmittedRows) : Json :=
  Json.arr #[toJson rows.id, toJson rows.key, toJson rows.numbers, Conformance.Flow.rowsState rows.state]

def asksMadeJson (a : Asks) : Json :=
  Json.arr #[toJson a.id, toJson a.key, toJson a.numbers, Conformance.Flow.rowsState a.state, toJson a.waiting]

def arrivalsMadeJson (a : Arrivals) : Json :=
  Json.arr #[toJson a.id, toJson a.call.id, toJson a.number, Json.arr (a.taken.map Conformance.Flow.itemJson).toArray,
    toJson a.follows, Conformance.Flow.arrivalsState a.state, toJson a.waiting]

/-- The logs held by key that hold rows, each with its rows, as JSON. -/
def keyedLogs {α : Type} (entries : List (Key × Log)) (format : RowFormat α) (shown : α → Json) : Json :=
  Json.arr ((entries.map (·.1)).eraseDups.filterMap fun key =>
    let rows := (logOf entries key).rows format
    if rows.isEmpty then none else some (Json.arr #[toJson key, Json.arr (rows.map shown).toArray])).toArray

/-- What the run holds as an invocation ends: the rows of every log, the in-flight markers, the
results whose journal row could not be written, what the run spent and holds under its cap, and
the driver's state: the results it gave the flow code with their stops, the rows it gave of each
key, the keys it gave the queue and cancelled on it, each flow call's state, each `EmittedRows`
and each `Arrivals`; the questions it gave of each key, each `Asks` with whether it waits, and the
questions that got an answer; and, when flow code sent a notice with an id in the invocation, each
notice it sent, `[key, id, ticket, outcome]` (`outcomeOf`). -/
def stateJson (cfg : PipelineConfig) (s : PipelineState) : Json :=
  let d := s.driver
  let notes := if s.notes.any (·.id.isSome) then
      [("notes", Json.arr ((List.range s.notes.length).filterMap fun i => (s.notes[i]?).map fun note =>
        Json.arr #[toJson note.key, toJson note.id, ticketJson note.ticket, outcomeJson (s.outcomeOf cfg i)]).toArray)]
    else []
  Json.mkObj <|
    [("journal", Json.arr ((journalRows cfg.format s.journal).map journalJson).toArray),
     ("notices", keyedLogs s.notices cfg.noticeFormat Conformance.Notices.rowJson),
     ("emitted", keyedLogs s.emitted cfg.emittedFormat Conformance.Emitted.rowJson),
     ("spend", Json.arr ((s.spendOf cfg).map Conformance.Spend.rowJson).toArray),
     ("arrivals", Json.arr ((s.arrivals.rows cfg.arrivalsFormat).map arrivalJson).toArray),
     ("inflight", Json.arr (s.inflight.map fun m => Json.arr #[toJson m.1, toJson m.2]).toArray),
     ("failed", Json.arr (s.failed.map fun f => Json.arr #[toJson f.1, toJson f.2]).toArray),
     ("spent", toJson s.runSpend.spent), ("held", heldJson s.runSpend.held),
     ("given", Json.arr (d.done.map givenJson).toArray),
     ("rowsGiven", Json.arr (d.emittedGiven.map fun g => Json.arr #[toJson g.1, toJson g.2]).toArray),
     ("sent", toJson d.sent.reverse), ("cancels", toJson d.cancels.reverse),
     ("calls", Json.arr (d.calls.map fun c => Json.arr #[toJson c.path.id, toJson (Conformance.Flow.state c.state)]).toArray),
     ("rows", Json.arr (d.emittedRows.map emittedRowsJson).toArray),
     ("arrivalsMade", Json.arr (d.arrivalsMade.map arrivalsMadeJson).toArray),
     ("asksGiven", Json.arr (d.asksGiven.map fun g => Json.arr #[toJson g.1, toJson g.2]).toArray),
     ("asksMade", Json.arr (d.asksMade.map asksMadeJson).toArray),
     ("answered", Json.arr (d.answered.map fun q => Json.arr #[toJson q.1, toJson q.2]).toArray)] ++ notes
      ++ [("cancelRows", Json.arr ((s.cancelRows cfg).map cancelJson).toArray)]

/-- Play a trace from its JSON: what each step reports, and the state as each invocation ended,
or why the trace could not be played. -/
def runTrace (text : String) : Json :=
  match Json.parse text >>= fun json => (FromJson.fromJson? json : Except String TraceSpec) with
  | .error message => Json.mkObj [("error", toJson message)]
  | .ok trace =>
    let cfg := trace.config.config
    let start : Play := { cfg := cfg, state := PipelineState.initial cfg }
    -- The state as an invocation ended: before the resume that follows it, or before the files a
    -- test changed after it.
    let (last, reports, states, _) := trace.steps.foldl
      (fun (acc : Play × Array Json × Array Json × Bool) step =>
        let (p, reports, states, found) := acc
        let states := if step.op == "found" || (step.op == "resume" && !found) then states.push (stateJson p.cfg p.state)
          else states
        let played := play p step
        let cfg := if step.op == "resume" then (step.config.map ConfigSpec.config).getD p.cfg else p.cfg
        ({ cfg := cfg, state := played.state }, reports.push (stepJson p.cfg p.state played), states, step.op == "found"))
      (start, #[], #[], false)
    Json.mkObj
      [("test", toJson trace.test), ("steps", Json.arr reports), ("states", Json.arr (states.push (stateJson last.cfg last.state)))]

end Conformance.Pipeline
