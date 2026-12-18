import Contraagent.Pipeline.Pipeline.Components
import Contraagent.Dispatch.Queue.Given
import Contraagent.Dispatch.Queue.Ids
import Contraagent.Dispatch.Queue.After
import Contraagent.Dispatch.Flow.Results
import Contraagent.Pipeline.Graph.Keyed

/-!
# Each key's result reaches the driver once in an invocation

The driver gives the queue each key once (`FlowDriverState.Reachable.sent_once`), and the
queue finishes each task once (`Contraagent.Reachable.finished_once`). Neither alone gives the
driver each key's result once: the queue accepts a task of a key whose task finished before,
and a driver beside a queue with tasks of its own gets the result of such a key twice. In a
run, every task in the queue came from a task call. The queue's `follow_up` queues nothing, so
the queue holds and reports only the tasks it was given (`QueueState.Given`), each the task
`task_of` made for one of the graph's nodes in the current invocation: of what the graph
decides, the node's (`Task.graphPart`), with the id `uuid4` made for it
(`PipelineState.Made`). The rest of the task, its fingerprint among it, is what the outside
answered at the task call, and reaches the queue and the resume's skip as it is; of a task
whose fingerprint is complete only as it starts, the queue takes the fingerprint, the outside
state's digest and their parts that the runner gives (`PipelineState.Called`). The queue knows no task of that id, for `uuid4` made it new, and
holds none of its key, for the driver gives the queue each key once; so it accepts the task.
Flow code waits for a task and reads its rows only through what a task call returned, so the
driver queues no key but at a task call (`Wired.held`, `Wired.known`), and gives the queue the key
then once the run attached it, or else as the run attaches it, with the task the call made
(`Wired.attach`). The graph holds one task of a
key (`Built.keys_distinct`), so the tasks of one key in the queue have one id.

So in every state a run reaches, the queue holds only tasks the graph made for their keys
(`Reachable.made_by_graph`); the keys of the results the queue gave the driver are those of
the tasks the queue's log shows finished, none refused as a duplicate (`Wired.results`); and
each key's result reached the driver once in the invocation (`Reachable.results_once`). Then
every result given to the flow code counts no row that was not given to it
(`Reachable.results_after_rows`): the driver's `results_after_rows` holds of the joined state.

The theorems assume one thing of the outside: the ids `uuid4` made for the tasks of the
current invocation do not collide (the ids of `ids`, as `Reachable` names the tasks). With two tasks of one
id, the queue would take the task of the second key for the first, which it knows, and leave
it out. A runner returns any outcome but `duplicate_key` and `skipped`
(`PipelineState.Reachable.done`).
-/

namespace Contraagent

variable {cause : CancelCause}

/-! ## The graph's tasks -/

namespace PipelineState

theorem graphCall_ok {s : PipelineState} {call : Option FlowCallPath} {decl : Declaration} {unit : String}
    {asked : Option Key} {after : List Key} {params : String} {node : GraphNode}
    (made : s.Creates call decl unit asked after params node) :
    (s.graphCall call decl unit asked after params).1.nodes = s.graph.nodes ++ [node] := by
  rcases addCall_ok made.1 with ⟨_, held⟩ | ⟨_, nodes⟩
  · exact absurd (List.mem_map_of_mem (f := (·.key)) held) made.2
  · exact nodes

theorem graphCall_error {s : PipelineState} {call : Option FlowCallPath} {decl : Declaration} {unit : String}
    {asked : Option Key} {after : List Key} {params : String} {why : GraphRefusal}
    (refused : (s.graphCall call decl unit asked after params).2 = .error why) :
    (s.graphCall call decl unit asked after params).1.nodes = s.graph.nodes :=
  addCall_error refused

/-- A task call creates the task `node` exactly when the graph takes it with a task it did not hold. -/
theorem createdBy_eq {s : PipelineState} {call : Option FlowCallPath} {decl : Declaration} {unit : String}
    {asked : Option Key} {after : List Key} {params : String} {node : GraphNode} :
    s.createdBy call decl unit asked after params = some node ↔ s.Creates call decl unit asked after params node := by
  unfold createdBy Creates
  constructor
  · intro made
    split at made
    · rename_i found answer
      split at made
      · cases made
      · rename_i fresh
        cases made
        refine ⟨answer, fun mem => fresh ?_⟩
        obtain ⟨old, oldMem, eq⟩ := List.mem_map.mp mem
        exact List.any_eq_true.mpr ⟨old, oldMem, by simp [eq]⟩
    · cases made
  · intro ⟨answer, fresh⟩
    rw [answer]
    have notHeld : s.graph.nodes.any (·.key == node.key) = false := by
      cases h : s.graph.nodes.any (·.key == node.key) with
      | false => rfl
      | true =>
        obtain ⟨old, mem, eq⟩ := List.any_eq_true.mp h
        exact absurd (List.mem_map.mpr ⟨old, mem, by simpa using eq⟩) fresh
    simp only [notHeld, Bool.false_eq_true, ↓reduceIte]

/-- A task call creates no task when the graph refuses it. -/
theorem createdBy_error {s : PipelineState} {call : Option FlowCallPath} {decl : Declaration} {unit : String}
    {asked : Option Key} {after : List Key} {params : String} {why : GraphRefusal}
    (refused : (s.graphCall call decl unit asked after params).2 = .error why) :
    s.createdBy call decl unit asked after params = none := by
  unfold createdBy
  rw [refused]

/-- A task call creates no task when the graph gives a task it holds. -/
theorem createdBy_found {s : PipelineState} {call : Option FlowCallPath} {decl : Declaration} {unit : String}
    {asked : Option Key} {after : List Key} {params : String} {node : GraphNode}
    (found : (s.graphCall call decl unit asked after params).2 = .ok node) (held : node.key ∈ s.graph.nodes.map (·.key)) :
    s.createdBy call decl unit asked after params = none := by
  have holds : s.graph.nodes.any (·.key == node.key) = true := by
    obtain ⟨old, mem, eq⟩ := List.mem_map.mp held
    exact List.any_eq_true.mpr ⟨old, mem, by simp [eq]⟩
  unfold createdBy
  rw [found]
  simp only [holds, ↓reduceIte]

/-- What a task call does, when the graph takes it with a task it creates. -/
theorem taskCall_called {cfg : PipelineConfig} {env : PipelineEnv} {s : PipelineState} {call : Option FlowCallPath}
    {decl : Declaration} {unit : String} {asked : Option Key} {after : List Key} {params : String}
    {node : GraphNode} (made : s.Creates call decl unit asked after params node) :
    s.taskCall cfg env call decl unit asked after params
      = PipelineState.drive cfg env
          { s with graph := (s.graphCall call decl unit asked after params).1, made := env.task :: s.made }
          (s.driver.add call node.key env.task.cancelUnawaited) [env.task] := by
  unfold taskCall
  rw [createdBy_eq.mpr made]

/-- What a task call does, when the graph refuses it. -/
theorem taskCall_refused {cfg : PipelineConfig} {env : PipelineEnv} {s : PipelineState} {call : Option FlowCallPath}
    {decl : Declaration} {unit : String} {asked : Option Key} {after : List Key} {params : String}
    {why : GraphRefusal} (refused : (s.graphCall call decl unit asked after params).2 = .error why) :
    s.taskCall cfg env call decl unit asked after params
      = { s with graph := (s.graphCall call decl unit asked after params).1 } := by
  unfold taskCall
  rw [createdBy_error refused]

/-- A task call that gives a task the graph holds changes nothing: the call names the key of that
task in its options, and flow code gets its `Pending` again (`addCall_found`). -/
theorem taskCall_found {cfg : PipelineConfig} {env : PipelineEnv} {s : PipelineState} {call : Option FlowCallPath}
    {decl : Declaration} {unit : String} {asked : Option Key} {after : List Key} {params : String}
    {node : GraphNode} (found : (s.graphCall call decl unit asked after params).2 = .ok node)
    (held : node.key ∈ s.graph.nodes.map (·.key)) :
    s.taskCall cfg env call decl unit asked after params = s := by
  have same : (s.graphCall call decl unit asked after params).1 = s.graph := addCall_found found held
  unfold taskCall
  rw [createdBy_found found held]
  dsimp only
  rw [same]

/-! ## What leaves the graph as it was -/

theorem handle_graph (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (event : QueueEvent) :
    (handle cfg env s event).graph = s.graph := by
  cases event with
  | start task attempt running slots =>
    simp only [handle]
    split <;> split <;> rfl
  | asked task number =>
    show (s.wakeAnswered cfg task.key number).graph = s.graph
    unfold wakeAnswered
    split <;> rfl
  | _ => rfl

theorem handleAll_graph (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState), (events.foldl (handle cfg env) s).graph = s.graph := by
  intro events
  induction events with
  | nil => intro s; rfl
  | cons event rest ih => intro s; exact (ih _).trans (handle_graph cfg env s event)

theorem withQueue_graph (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (q : QueueState) :
    (s.withQueue cfg env q).graph = s.graph :=
  handleAll_graph cfg env _ _

theorem tellCancel_graph (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) :
    (s.tellCancel cfg env key).graph = s.graph := by
  unfold tellCancel
  dsimp only
  split
  · exact withQueue_graph cfg env _ _
  · exact withQueue_graph cfg env _ _

theorem cancelTask_graph (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) (reason : String) :
    (s.cancelTask cfg env key reason cause).1.graph = s.graph :=
  cancelTask_induct (·.graph = s.graph) rfl fun _ => tellCancel_graph cfg env _ key

theorem cancelOne_graph (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) :
    (s.cancelOne cfg env key).graph = s.graph :=
  cancelTask_graph cfg env s key unawaitedReason

theorem cancelEach_graph (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), (keys.foldl (cancelOne cfg env) s).graph = s.graph := by
  intro keys
  induction keys with
  | nil => intro s; rfl
  | cons key rest ih => intro s; exact (ih _).trans (cancelOne_graph cfg env s key)

theorem drive_graph (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (driver : FlowDriverState)
    (made : List Task) : (s.drive cfg env driver made).graph = s.graph := by
  unfold drive
  dsimp only
  rw [cancelEach_graph, withQueue_graph]

/-! ## What leaves the tasks the task calls made as they were -/

theorem handle_made (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (event : QueueEvent) :
    (handle cfg env s event).made = s.made := by
  cases event with
  | start task attempt running slots =>
    simp only [handle]
    split <;> split <;> rfl
  | asked task number =>
    show (s.wakeAnswered cfg task.key number).made = s.made
    unfold wakeAnswered
    split <;> rfl
  | _ => rfl

theorem handleAll_made (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState), (events.foldl (handle cfg env) s).made = s.made := by
  intro events
  induction events with
  | nil => intro s; rfl
  | cons event rest ih => intro s; exact (ih _).trans (handle_made cfg env s event)

theorem withQueue_made (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (q : QueueState) :
    (s.withQueue cfg env q).made = s.made :=
  handleAll_made cfg env _ _

theorem tellCancel_made (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) :
    (s.tellCancel cfg env key).made = s.made := by
  unfold tellCancel
  dsimp only
  split
  · exact withQueue_made cfg env _ _
  · exact withQueue_made cfg env _ _

theorem cancelTask_made (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (key : Key) (reason : String) :
    (s.cancelTask cfg env key reason cause).1.made = s.made :=
  cancelTask_induct (·.made = s.made) rfl fun _ => tellCancel_made cfg env _ key

theorem cancelEach_made (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), (keys.foldl (cancelOne cfg env) s).made = s.made := by
  intro keys
  induction keys with
  | nil => intro s; rfl
  | cons key rest ih => intro s; exact (ih _).trans (cancelTask_made cfg env s key unawaitedReason)

theorem drive_made (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (driver : FlowDriverState)
    (made : List Task) : (s.drive cfg env driver made).made = s.made := by
  unfold drive
  dsimp only
  rw [cancelEach_made, withQueue_made]

theorem poll_graph {cfg : PipelineConfig} (s : PipelineState) (key : Key) : (s.poll cfg key).graph = s.graph := by
  unfold poll
  split
  · rfl
  · split <;> rfl

/-- The id and the key of each task a task call made. -/
def drawn (ids : List Task) : List (String × Key) :=
  ids.map fun task => (task.id, task.key)

theorem drawn_ids (ids : List Task) : (drawn ids).map (·.1) = ids.map (·.id) := by
  simp [drawn]

/-- In every state a run reaches, the graph is one the current invocation's flow builds, and
the ids `uuid4` made in the invocation are one for each task the graph holds, the latest
first. -/
theorem Reachable.drawn {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) :
    (PipelineState.drawn ids).map (·.2) = (s.graph.nodes.map (·.key)).reverse := by
  induction h with
  | start => rfl
  | @called _ _ s env call decl unit asked after params node _ made decided ih =>
    rw [taskCall_called made, drive_graph]
    show (PipelineState.drawn (env.task :: _)).map (·.2)
      = ((s.graphCall call decl unit asked after params).1.nodes.map (·.key)).reverse
    rw [graphCall_ok made]
    have key : env.task.key = node.key := congrArg Task.key decided
    simp only [PipelineState.drawn, List.map_map] at ih ⊢
    simp [← ih, key]
  | @refused _ _ s env call decl unit asked after params why _ refused ih =>
    rw [taskCall_refused refused]
    show _ = ((s.graphCall call decl unit asked after params).1.nodes.map (·.key)).reverse
    rw [graphCall_error refused, ih]
  | createTop _ _ ih => rw [drive_graph]; exact ih
  | create _ _ _ _ ih => rw [drive_graph]; exact ih
  | wait _ _ _ _ _ ih => rw [drive_graph]; exact ih
  | give _ _ ih => rw [drive_graph]; exact ih
  | cancelled _ _ _ ih => rw [drive_graph]; exact ih
  | ended _ _ _ _ ih => rw [drive_graph]; exact ih
  | closeStuck _ _ _ ih => rw [drive_graph]; exact ih
  | attach _ _ ih => rw [PipelineState.attach, drive_graph]; exact ih
  | endStuck _ _ _ ih => rw [drive_graph]; exact ih
  | cancelRest _ _ ih => rw [drive_graph]; exact ih
  | closeRest _ _ ih => rw [drive_graph]; exact ih
  | iterate _ _ _ _ _ ih => rw [drive_graph]; exact ih
  | nextRow _ _ _ _ ih => rw [drive_graph]; exact ih
  | closeRows _ _ _ ih => rw [drive_graph]; exact ih
  | arrivals _ _ _ _ _ ih => rw [drive_graph]; exact ih
  | addSource _ _ _ _ _ ih => rw [drive_graph]; exact ih
  | nextArrival _ _ _ _ ih => rw [drive_graph]; exact ih
  | closeArrivals _ _ _ ih => rw [drive_graph]; exact ih
  | started _ _ _ _ ih => rw [drive_graph]; exact ih
  | pass _ _ ih => rw [withQueue_graph]; exact ih
  | done _ _ _ _ _ _ _ _ _ _ _ ih => rw [withQueue_graph]; exact ih
  | giveUp _ _ ih => rw [withQueue_graph]; exact ih
  | take _ _ _ _ _ _ ih => exact ih
  | ask _ _ _ _ _ ih => exact ih
  | emit _ _ _ _ _ _ ih => exact ih
  | poll _ _ _ _ ih => rw [poll_graph]; exact ih
  | reserve _ _ _ _ ih => exact ih
  | stop _ ih => exact ih
  | settle _ _ _ _ ih => exact ih
  | personNotice _ _ _ ih => exact ih
  | notify key id text _ ih => rcases notify_cases cfg _ key id text with is | is <;> rw [is] <;> exact ih
  | question _ _ _ _ _ _ _ ih => exact ih
  | pollAsk key written _ _ _ ih => rw [(pollAsk_step cfg _ key written).shape]; exact ih
  | handAnswer _ _ _ _ _ _ _ ih => exact ih
  | answer key number text _ ih => rw [(answer_step cfg _ key number text).shape]; exact ih
  | closeAsked env ready now lost _ ih => rw [(closeAsked_step cfg _ env ready now lost).shape]; exact ih
  | iterateAsks _ _ _ _ _ ih => rw [drive_graph]; exact ih
  | nextAsk _ _ _ _ ih => rw [drive_graph]; exact ih
  | closeAsks _ _ _ ih => rw [drive_graph]; exact ih
  | awaitOutcome _ _ _ _ _ _ _ ih => rw [drive_graph]; exact ih
  | readNotices _ _ ih => exact ih
  | cancelTask env key reason _ _ ih => rw [cancelTask_graph]; exact ih
  | @deadline _ _ s env call seconds inside _ ih =>
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih
    · rw [drive_graph]; exact ih
  | clock _ _ ih => rw [drive_graph]; exact ih
  | dueRecorded _ _ ih => rw [drive_graph]; exact ih
  | resume _ _ => rfl

/-- In every state a run reaches, the ids `uuid4` made in the current invocation are of keys
no two alike. -/
theorem Reachable.keys_drawn {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) : ((PipelineState.drawn ids).map (·.2)).Nodup := by
  rw [h.drawn]
  exact (List.reverse_perm _).nodup_iff.mpr h.components.graph.keys_distinct

end PipelineState

/-! ## The tasks the graph made -/

namespace PipelineState

/-- `task` is a task a task call made in the current invocation (`ids`), or, for a task whose
fingerprint is complete only as it starts, that task as a runner gives it as it starts
(`QueueEnv.started`): with the fingerprint, the outside state's digest and the parts of the
runner's answer, and the rest of the task the call made. -/
def Called (ids : List Task) (task : Task) : Prop :=
  ∃ made ∈ ids, task = made ∨ (made.fingerprintAtStart = true ∧ ∃ env : QueueEnv, task = env.started made)

theorem Called.drawn {ids : List Task} {task : Task} (h : Called ids task) :
    (task.id, task.key) ∈ PipelineState.drawn ids := by
  obtain ⟨made, mem, same | ⟨_, env, started⟩⟩ := h
  · exact List.mem_map.mpr ⟨made, mem, by rw [same]⟩
  · exact List.mem_map.mpr ⟨made, mem, by rw [started]; rfl⟩

theorem Called.mono {ids more : List Task} {task : Task} (h : Called ids task) (sub : ∀ t ∈ ids, t ∈ more) :
    Called more task :=
  h.elim fun made ⟨mem, how⟩ => ⟨made, sub made mem, how⟩

/-- A task as a runner gives it as it starts is a task a task call made, when the task the
queue held is. -/
theorem Called.started {ids : List Task} {task : Task} (h : Called ids task) (env : QueueEnv)
    (atStart : task.fingerprintAtStart = true) : Called ids (env.started task) := by
  obtain ⟨made, mem, same | ⟨madeAtStart, earlier, started⟩⟩ := h
  · subst same
    exact ⟨task, mem, .inr ⟨atStart, env, rfl⟩⟩
  · refine ⟨made, mem, .inr ⟨madeAtStart, { env with starting := fun _ => env.starting task }, ?_⟩⟩
    subst started
    rfl

/-- A task the graph made in the current invocation, of one of `keys`: its key is one of
them, it is the task a task call made, or that task as a runner gives it as it starts
(`Called`), and what the graph decides of it is what a node of `graph` decides
(`Task.graphPart`). -/
def Made (graph : GraphState) (ids : List Task) (keys : List Key) (task : Task) : Prop :=
  task.key ∈ keys ∧ Called ids task ∧ ∃ node ∈ graph.nodes, task.graphPart = node.task task.id

theorem Made.mono {graph more : GraphState} {ids drawn : List Task} {keys sent : List Key} {task : Task}
    (made : Made graph ids keys task) (nodes : ∀ node ∈ graph.nodes, node ∈ more.nodes)
    (moreIds : ∀ entry ∈ ids, entry ∈ drawn) (moreKeys : ∀ key ∈ keys, key ∈ sent) : Made more drawn sent task :=
  ⟨moreKeys _ made.1, made.2.1.mono moreIds, made.2.2.elim fun node ⟨held, its⟩ => ⟨node, nodes node held, its⟩⟩

/-- The queue's callbacks in a run queue no follow-up, and a task as it starts is, of what the
graph decides, the task the queue held: the runner gives only its fingerprint, the outside
state's digest and their parts. -/
theorem queueEnv_closed (cfg : PipelineConfig) (s : PipelineState) (env : PipelineEnv) (graph : GraphState) (ids : List Task)
    (keys : List Key) : (s.queueEnv cfg env).Closed (Made graph ids keys) :=
  ⟨fun _ => rfl, fun _ made atStart => ⟨made.1, made.2.1.started _ atStart, made.2.2⟩⟩

end PipelineState

/-! ## The queue is given the graph's tasks -/

/-- A task of an id the queue does not know and of a key that is not in flight, given to a
queue that holds only tasks `P` accepts: it is accepted, and the log tells of it as queued. -/
theorem extend_one {P : Task → Prop} {env : QueueEnv} (closed : env.Closed P) {q : QueueState} (h : q.Given P)
    (task : Task) (ok : P task) (newId : task.id ∉ q.known) (newKey : task.key ∉ q.inflight) :
    QueueState.Keeps P q (extend env q [task]) ∧ QueueEvent.queued task ∈ (extend env q [task]).log := by
  obtain ⟨accepted, added, told⟩ := h.add closed task ok newId newKey
  have known : q.known.contains task.id = false := by simpa using newId
  have parts : Contraagent.add env q task = ((Contraagent.add env q task).1, true) := by
    rw [← accepted]
  have unfolded : extend env q [task] = (Contraagent.add env q task).1 := by
    conv => lhs; unfold Contraagent.extend
    rw [known]
    simp only [Bool.false_eq_true, ↓reduceIte]
    rw [parts]
    rfl
  rw [unfolded]
  exact ⟨added, told⟩

/-! ## Lists that grow at their head -/

theorem addedEvents_suffix {before after : QueueState} (grew : before.log <:+ after.log) :
    after.log = (addedEvents before after).reverse ++ before.log := by
  obtain ⟨new, eq⟩ := grew
  unfold addedEvents
  rw [← eq, List.length_append, Nat.add_sub_cancel, List.take_left' rfl, List.reverse_reverse]

theorem newer_same (keys : List Key) : newer keys keys = [] := by
  simp [newer]

theorem newer_cons (key : Key) (keys : List Key) : newer keys (key :: keys) = [key] := by
  simp [newer]


namespace PipelineState

/-! ## The keys of the results the queue reports -/

theorem finishedKeys_finished (result : TaskResult) (own : result.stop ≠ Stop.duplicateKey) (rest : List QueueEvent) :
    finishedKeys (.finished result :: rest) = result.task.key :: finishedKeys rest := by
  simp [finishedKeys, own]

theorem finishedKeys_other (event : QueueEvent) (other : ∀ result, event ≠ .finished result) (rest : List QueueEvent) :
    finishedKeys (event :: rest) = finishedKeys rest := by
  cases event with
  | finished result => exact absurd rfl (other result)
  | _ => simp [finishedKeys]

theorem finishedKeys_append (a b : List QueueEvent) : finishedKeys (a ++ b) = finishedKeys a ++ finishedKeys b := by
  simp [finishedKeys, List.filterMap_append]

theorem finishedKeys_reverse (log : List QueueEvent) : finishedKeys log.reverse = (finishedKeys log).reverse := by
  simp [finishedKeys, List.filterMap_reverse]

theorem mem_finishedKeys {log : List QueueEvent} {key : Key} :
    key ∈ finishedKeys log ↔ ∃ result, QueueEvent.finished result ∈ log ∧ result.stop ≠ Stop.duplicateKey
      ∧ result.task.key = key := by
  unfold finishedKeys
  rw [List.mem_filterMap]
  constructor
  · rintro ⟨event, mem, eq⟩
    cases event with
    | finished result =>
      simp only [bne_iff_ne, ne_eq] at eq
      split at eq
      · rename_i own
        simp only [Option.some.injEq] at eq
        exact ⟨result, mem, own, eq⟩
      · cases eq
    | _ => simp at eq
  · rintro ⟨result, mem, own, rfl⟩
    exact ⟨_, mem, by simp [own]⟩

/-- A log that shows each task finished once at most, and the tasks of one key that finished
with one id, shows each key finished once at most. -/
theorem finishedKeys_nodup :
    ∀ (log : List QueueEvent), (∀ id, finishedOf id log ≤ 1) →
      (∀ a b, QueueEvent.finished a ∈ log → QueueEvent.finished b ∈ log → a.task.key = b.task.key →
        a.task.id = b.task.id) →
      (finishedKeys log).Nodup := by
  intro log
  induction log with
  | nil => intro _ _; exact List.nodup_nil
  | cons event rest ih =>
    intro once keyed
    have restOnce : ∀ id, finishedOf id rest ≤ 1 := fun id => by
      have := once id
      simp only [finishedOf, List.countP_cons] at this ⊢
      omega
    have restKeyed : ∀ a b, QueueEvent.finished a ∈ rest → QueueEvent.finished b ∈ rest → a.task.key = b.task.key →
        a.task.id = b.task.id :=
      fun a b ma mb same => keyed a b (List.mem_cons_of_mem _ ma) (List.mem_cons_of_mem _ mb) same
    have later := ih restOnce restKeyed
    by_cases finishing : ∃ result, event = .finished result ∧ result.stop ≠ Stop.duplicateKey
    · obtain ⟨result, rfl, own⟩ := finishing
      rw [finishedKeys_finished result own]
      refine List.nodup_cons.mpr ⟨fun mem => ?_, later⟩
      obtain ⟨other, held, _, same⟩ := mem_finishedKeys.mp mem
      have ids : other.task.id = result.task.id :=
        keyed other result (List.mem_cons_of_mem _ held) List.mem_cons_self same
      have twice := once result.task.id
      have before : 0 < finishedOf result.task.id rest :=
        List.countP_pos_iff.mpr ⟨_, held, by simp [ids]⟩
      have step : finishedOf result.task.id (QueueEvent.finished result :: rest) = finishedOf result.task.id rest + 1 := by
        simp [finishedOf]
      rw [step] at twice
      omega
    · have skipped : finishedKeys (event :: rest) = finishedKeys rest := by
        cases event with
        | finished result =>
          have dup : result.stop = Stop.duplicateKey := by
            by_cases own : result.stop = Stop.duplicateKey
            · exact own
            · exact absurd ⟨result, rfl, own⟩ finishing
          simp [finishedKeys, dup]
        | _ => simp [finishedKeys]
      rw [skipped]
      exact later

/-! ## The run's handling of what the queue reports -/

theorem resultOf_key {cfg : PipelineConfig} (s : PipelineState) (env : PipelineEnv) (result : TaskResult) :
    (s.resultOf cfg env result).key = result.task.key := by
  unfold resultOf
  split <;> rfl

theorem resultOf_stop {cfg : PipelineConfig} (s : PipelineState) (env : PipelineEnv) (result : TaskResult) :
    (s.resultOf cfg env result).stop = result.stop := by
  unfold resultOf
  split
  · rename_i skipped
    simp only [beq_iff_eq] at skipped
    rw [skipped]
    rfl
  · rfl

theorem withCancel_key {cfg : PipelineConfig} (s : PipelineState) (result : FlowResult) :
    (s.withCancel cfg result).key = result.key := by
  unfold withCancel
  split <;> rfl

theorem withCancel_stop {cfg : PipelineConfig} (s : PipelineState) (result : FlowResult) :
    (s.withCancel cfg result).stop = result.stop := by
  unfold withCancel
  split <;> rfl

theorem withCancel_emitted {cfg : PipelineConfig} (s : PipelineState) (result : FlowResult) :
    (s.withCancel cfg result).emitted = result.emitted := by
  unfold withCancel
  split <;> rfl

theorem withCancel_asked {cfg : PipelineConfig} (s : PipelineState) (result : FlowResult) :
    (s.withCancel cfg result).asked = result.asked := by
  unfold withCancel
  split <;> rfl

/-- Of a key whose cancel the cancels log does not record, the result the run gives the driver is the
queue's. -/
theorem withCancel_none {cfg : PipelineConfig} (s : PipelineState) (result : FlowResult)
    (none_ : s.cancelOf cfg result.key = none) : s.withCancel cfg result = result := by
  unfold withCancel
  rw [none_]

/-- What handling one event does: the queue stays as it was but for a wake of a waiting task
(`Woken`), the places and the graph stay as they were; a key
gains a `polled` entry only at a start of its task; and the driver gets the
result of a task that finished, and else changes only in its waits for an outcome, which the run's
read of a notices log ends (`readNotices`, in `place`), and in the outcomes that read gives the flow
code, with the `Arrivals` it wakes (`FlowDriverState.DecidedOnly`). -/
theorem handle_parts (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (event : QueueEvent) :
    Woken s.queue (handle cfg env s event).queue ∧ (handle cfg env s event).replay = s.replay
      ∧ (∀ key, ((handle cfg env s event).polled.lookup key).isSome = true →
          (s.polled.lookup key).isSome = true
            ∨ ∃ task attempt running slots, event = .start task attempt running slots ∧ task.key = key)
      ∧ ((∃ result, event = .finished result
            ∧ (handle cfg env s event).driver
              = FlowDriverState.followUp s.replay s.driver (s.withCancel cfg (s.resultOf cfg env result)))
        ∨ ((∀ result, event ≠ .finished result)
            ∧ FlowDriverState.DecidedOnly s.driver (handle cfg env s event).driver)) := by
  cases event with
  | finished result => exact ⟨.refl, rfl, fun _ held => Or.inl held, Or.inl ⟨result, rfl, rfl⟩⟩
  | start task attempt running slots =>
    simp only [handle]
    split
    · split <;> exact ⟨.refl, rfl, fun _ held => Or.inl held, Or.inr ⟨(fun _ no => nomatch no), rfl⟩⟩
    · split
      · refine ⟨.refl, rfl, fun key held => ?_, Or.inr ⟨(fun _ no => nomatch no), rfl⟩⟩
        simp only [PipelineState.place, PipelineState.readNotices, FlowDriverState.decided, PipelineState.withNotices,
          PipelineState.mark, PipelineState.beginLife, PipelineState.withPolled, lookup_set] at held
        by_cases same : key = task.key
        · exact Or.inr ⟨task, attempt, running, slots, rfl, same.symm⟩
        · simp only [same, ↓reduceIte] at held
          exact Or.inl held
      · exact ⟨.refl, rfl, fun _ held => Or.inl held, Or.inr ⟨(fun _ no => nomatch no), rfl⟩⟩
  | queued => exact ⟨.refl, rfl, fun _ held => Or.inl held, Or.inr ⟨(fun _ no => nomatch no), rfl⟩⟩
  | duplicateKeyRefused => exact ⟨.refl, rfl, fun _ held => Or.inl held, Or.inr ⟨(fun _ no => nomatch no), rfl⟩⟩
  | retry => exact ⟨.refl, rfl, fun _ held => Or.inl held, Or.inr ⟨(fun _ no => nomatch no), rfl⟩⟩
  | throttle => exact ⟨.refl, rfl, fun _ held => Or.inl held, Or.inr ⟨(fun _ no => nomatch no), rfl⟩⟩
  | deferred => exact ⟨.refl, rfl, fun _ held => Or.inl held, Or.inr ⟨(fun _ no => nomatch no), rfl⟩⟩
  | result => exact ⟨.refl, rfl, fun _ held => Or.inl held, Or.inr ⟨(fun _ no => nomatch no), rfl⟩⟩
  | ended => exact ⟨.refl, rfl, fun _ held => Or.inl held, Or.inr ⟨(fun _ no => nomatch no), rfl⟩⟩
  | continued => exact ⟨.refl, rfl, fun _ held => Or.inl held, Or.inr ⟨(fun _ no => nomatch no), rfl⟩⟩
  | asked task number =>
    simp only [handle, wakeAnswered]
    split
    · exact ⟨.one _ _ _, rfl, fun _ held => Or.inl held, Or.inr ⟨(fun _ no => nomatch no), rfl⟩⟩
    · exact ⟨.refl, rfl, fun _ held => Or.inl held, Or.inr ⟨(fun _ no => nomatch no), rfl⟩⟩

theorem handleAll_queue (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState), Woken s.queue (events.foldl (handle cfg env) s).queue := by
  intro events
  induction events with
  | nil => intro s; exact .refl
  | cons event rest ih => intro s; exact (handle_parts cfg env s event).1.trans (ih _)

/-- After a call of the queue, the run holds the queue the call returned. -/
theorem withQueue_queue (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (q : QueueState) :
    Woken q (s.withQueue cfg env q).queue := by
  unfold withQueue
  exact handleAll_queue cfg env (addedEvents s.queue q) { s with queue := q }

/-- `t` holds what `Given P` says when `q` does. -/
theorem _root_.Contraagent.Woken.given {P : Task → Prop} {q t : QueueState} (h : Woken q t) (holds : q.Given P) : t.Given P := by
  induction h with
  | refl => exact holds
  | wake key question _ ih => exact (ih.wake key question).1

theorem withQueue_log (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (q : QueueState) :
    (s.withQueue cfg env q).queue.log = q.log :=
  (withQueue_queue cfg env s q).log

theorem withQueue_running (cfg : PipelineConfig) (env : PipelineEnv) (s : PipelineState) (q : QueueState) :
    (s.withQueue cfg env q).queue.running = q.running :=
  (withQueue_queue cfg env s q).running

/-- What handling events, none of which tells of a refused duplicate, took the run from `s` to
`t`: the queue, the places, the graph, what the driver gave the queue, whether it is attached
and the results it gave stay as they were; the results the driver keeps stay the tasks' own;
the driver gets the keys of the tasks the events show finished; and a key gains a `polled`
entry only at an event that shows its task start. -/
structure Handled (s t : PipelineState) (events : List QueueEvent) : Prop where
  queue : Woken s.queue t.queue
  replay : t.replay = s.replay
  graph : t.graph = s.graph
  sent : t.driver.sent = s.driver.sent
  attached : t.driver.attached = s.driver.attached
  queuedKeys : t.driver.queuedKeys = s.driver.queuedKeys
  made : t.made = s.made
  done : t.driver.done = s.driver.done
  given : t.driver.given = s.driver.given
  own : t.driver.OwnResults
  results : t.driver.resultKeys.Perm (s.driver.resultKeys ++ finishedKeys events)
  polled : ∀ key, (t.polled.lookup key).isSome = true →
    (s.polled.lookup key).isSome = true
      ∨ ∃ task attempt running slots, QueueEvent.start task attempt running slots ∈ events ∧ task.key = key

theorem handleAll_parts (cfg : PipelineConfig) (env : PipelineEnv) :
    ∀ (events : List QueueEvent) (s : PipelineState), (∀ event ∈ events, event.refused = false) →
      s.driver.OwnResults → Handled s (events.foldl (handle cfg env) s) events := by
  intro events
  induction events with
  | nil =>
    intro s _ own
    exact ⟨.refl, rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl, own, by simp [finishedKeys], fun _ held => Or.inl held⟩
  | cons event rest ih =>
    intro s plain own
    obtain ⟨queue, replay, polled, how⟩ := handle_parts cfg env s event
    have restPlain : ∀ other ∈ rest, other.refused = false := fun other mem => plain other (List.mem_cons_of_mem _ mem)
    have one : (handle cfg env s event).driver.sent = s.driver.sent
        ∧ (handle cfg env s event).driver.attached = s.driver.attached
        ∧ (handle cfg env s event).driver.queuedKeys = s.driver.queuedKeys
        ∧ (handle cfg env s event).driver.done = s.driver.done
        ∧ (handle cfg env s event).driver.given = s.driver.given
        ∧ (handle cfg env s event).driver.OwnResults
        ∧ (handle cfg env s event).driver.resultKeys.Perm (s.driver.resultKeys ++ finishedKeys [event]) := by
      rcases how with ⟨result, rfl, driver⟩ | ⟨other, driver⟩ <;> rw [driver]
      · have dup : result.stop ≠ Stop.duplicateKey := by
          have := plain _ List.mem_cons_self
          simpa [QueueEvent.refused] using this
        obtain ⟨done, given, _⟩ :=
          FlowDriverState.followUp_frame s.replay s.driver (s.withCancel cfg (s.resultOf cfg env result))
        refine ⟨(FlowDriverState.followUp_sent _ _ _).1, (FlowDriverState.followUp_sent _ _ _).2,
          FlowDriverState.followUp_queuedKeys _ _ _, done, given,
          FlowDriverState.ownResults_followUp own _ _ ?_, ?_⟩
        · rw [withCancel_stop, resultOf_stop]; exact dup
        · rw [finishedKeys_finished result dup, finishedKeys, List.filterMap_nil]
          have := FlowDriverState.followUp_resultKeys s.replay s.driver (s.withCancel cfg (s.resultOf cfg env result))
          rw [withCancel_key, resultOf_key] at this
          exact this
      · refine ⟨rfl, rfl, rfl, rfl, rfl, own, ?_⟩
        rw [finishedKeys_other event other, finishedKeys, List.filterMap_nil, List.append_nil]
        exact List.Perm.refl _
    have later := ih (handle cfg env s event) restPlain one.2.2.2.2.2.1
    refine ⟨queue.trans later.queue, later.replay.trans replay, later.graph.trans (handle_graph cfg env s event),
      later.sent.trans one.1, later.attached.trans one.2.1, later.queuedKeys.trans one.2.2.1,
      later.made.trans (handle_made cfg env s event), later.done.trans one.2.2.2.1, later.given.trans one.2.2.2.2.1,
      later.own, ?_, ?_⟩
    · refine later.results.trans ?_
      have split : finishedKeys (event :: rest) = finishedKeys [event] ++ finishedKeys rest := by
        rw [← finishedKeys_append]; rfl
      rw [split, ← List.append_assoc]
      exact one.2.2.2.2.2.2.append_right _
    · intro key held
      rcases later.polled key held with mid | ⟨task, attempt, running, slots, mem, its⟩
      · rcases polled key mid with old | ⟨task, attempt, running, slots, eq, its⟩
        · exact Or.inl old
        · exact Or.inr ⟨task, attempt, running, slots, by rw [eq]; exact List.mem_cons_self, its⟩
      · exact Or.inr ⟨task, attempt, running, slots, List.mem_cons_of_mem _ mem, its⟩

/-! ## What holds of the queue and the driver in every state a run reaches -/

/-- What holds of the queue, the driver and the graph of a run, with the ids `ids` `uuid4` made
in the current invocation: before the attach the driver gave the queue no key; the queue holds and
reports only tasks the graph made for keys the driver gave it, and none refused as a duplicate; the
log tells of a task of each key the driver gave as queued; the keys of the results the queue gave the
driver are those of the tasks its log shows finished; the results the driver keeps are the tasks'
own; the driver queued the key of each task the graph holds, and only those; the run keeps the tasks
the task calls made, each what the graph decides of it; and a key has a `polled` entry only when the
log tells of a start of its task. -/
structure Wired (ids : List Task) (s : PipelineState) : Prop where
  unattached : s.driver.attached = false → s.driver.sent = []
  given : s.queue.Given (Made s.graph ids s.driver.sent)
  queued : ∀ key ∈ s.driver.sent, ∃ task, task.key = key ∧ QueueEvent.queued task ∈ s.queue.log
  results : s.driver.resultKeys.Perm (finishedKeys s.queue.log)
  own : s.driver.OwnResults
  held : ∀ node ∈ s.graph.nodes, node.key ∈ s.driver.queuedKeys
  known : ∀ key ∈ s.driver.queuedKeys, key ∈ s.graph.nodes.map (·.key)
  made : s.made = ids
  graphed : ∀ task ∈ ids, ∃ node ∈ s.graph.nodes, task.graphPart = node.task task.id
  started : ∀ key, (s.polled.lookup key).isSome = true →
    ∃ task attempt running slots, QueueEvent.start task attempt running slots ∈ s.queue.log ∧ task.key = key

/-- A key whose result the driver keeps or gave is one it gave the queue. -/
theorem Wired.resultKeys_sent {ids : List Task} {s : PipelineState} (h : Wired ids s) {key : Key}
    (mem : key ∈ s.driver.resultKeys) : key ∈ s.driver.sent := by
  obtain ⟨result, held, _, its⟩ := mem_finishedKeys.mp (h.results.subset mem)
  rw [← its]
  exact (h.given.log _ held).1.1

/-- A key the driver gave the queue is one it queued. -/
theorem sent_queued {replay : List (Key × Nat)} {d : FlowDriverState} (reached : FlowDriverState.Reachable replay d)
    {key : Key} (mem : key ∈ d.sent) : key ∈ d.queuedKeys := by
  rw [← reached.keys.sent]
  exact List.mem_append_left _ (List.mem_reverse.mpr mem)

/-- A call of the queue that keeps what the queue holds, then the handling of what it added
to its log. -/
theorem wired_withQueue {cfg : PipelineConfig} {ids : List Task} {s : PipelineState} (env : PipelineEnv)
    {q : QueueState} (unattached : s.driver.attached = false → s.driver.sent = [])
    (results : s.driver.resultKeys.Perm (finishedKeys s.queue.log)) (own : s.driver.OwnResults)
    (held : ∀ node ∈ s.graph.nodes, node.key ∈ s.driver.queuedKeys)
    (known : ∀ key ∈ s.driver.queuedKeys, key ∈ s.graph.nodes.map (·.key)) (made : s.made = ids)
    (graphed : ∀ task ∈ ids, ∃ node ∈ s.graph.nodes, task.graphPart = node.task task.id)
    (started : ∀ key, (s.polled.lookup key).isSome = true →
      ∃ task attempt running slots, QueueEvent.start task attempt running slots ∈ s.queue.log ∧ task.key = key)
    (given : q.Given (Made s.graph ids s.driver.sent)) (grew : s.queue.log <:+ q.log)
    (queued : ∀ key ∈ s.driver.sent, ∃ task, task.key = key ∧ QueueEvent.queued task ∈ q.log) :
    Wired ids (s.withQueue cfg env q) := by
  have log := addedEvents_suffix grew
  have plain : ∀ event ∈ addedEvents s.queue q, event.refused = false := fun event mem =>
    (given.log event (by rw [log]; exact List.mem_append_left _ (List.mem_reverse.mpr mem))).2
  have parts := handleAll_parts cfg env (addedEvents s.queue q) { s with queue := q } plain own
  unfold withQueue
  refine ⟨by rw [parts.attached, parts.sent]; exact unattached, by rw [parts.graph, parts.sent]; exact parts.queue.given given,
    by rw [parts.queue.log, parts.sent]; exact queued, ?_, parts.own, by rw [parts.graph, parts.queuedKeys]; exact held,
    by rw [parts.graph, parts.queuedKeys]; exact known, by rw [parts.made]; exact made,
    by rw [parts.graph]; exact graphed, ?_⟩
  · rw [parts.queue.log]
    refine parts.results.trans ?_
    rw [log, finishedKeys_append, finishedKeys_reverse]
    exact ((results.append_right _).trans List.perm_append_comm).trans
      (List.Perm.append_right _ (List.reverse_perm _).symm)
  · intro key has
    rw [parts.queue.log]
    rcases parts.polled key has with old | ⟨task, attempt, running, slots, mem, its⟩
    · obtain ⟨task, attempt, running, slots, mem, its⟩ := started key old
      exact ⟨task, attempt, running, slots, grew.subset mem, its⟩
    · exact ⟨task, attempt, running, slots, by rw [log]; exact List.mem_append_left _ (List.mem_reverse.mpr mem), its⟩

/-- A step about questions keeps it: the queue holds the same tasks. -/
theorem Wired.asksStep {ids : List Task} {s t : PipelineState} (h : Wired ids s) (step : AsksStep s t) : Wired ids t := by
  have given := step.woken.given h.given
  rw [step.woken.shape] at given
  rw [step.shape]
  exact { h with given := given }

theorem Wired.withQueue {cfg : PipelineConfig} {ids : List Task} {s : PipelineState} (h : Wired ids s)
    (env : PipelineEnv) {q : QueueState} (keeps : QueueState.Keeps (Made s.graph ids s.driver.sent) s.queue q) :
    Wired ids (s.withQueue cfg env q) :=
  wired_withQueue env h.unattached h.results h.own h.held h.known h.made h.graphed h.started keeps.1 keeps.2
    fun key mem => (h.queued key mem).imp fun _ ⟨its, told⟩ => ⟨its, keeps.2.subset told⟩

theorem Wired.withNotices {cfg : PipelineConfig} {ids : List Task} {s : PipelineState} (h : Wired ids s) (key : Key)
    (change : List NoticeRow → List NoticeRow) : Wired ids (s.withNotices cfg key change) :=
  ⟨h.unattached, h.given, h.queued, h.results, h.own, h.held, h.known, h.made, h.graphed, h.started⟩

/-- The run's read of a notices log keeps it: it changes nothing of the driver but its waits for an
outcome, the outcomes it gives and the `Arrivals` it wakes. -/
theorem Wired.readNotices {cfg : PipelineConfig} {ids : List Task} {s : PipelineState} (h : Wired ids s) (key : Key) :
    Wired ids (s.readNotices cfg key) :=
  ⟨h.unattached, h.given, h.queued, h.results, h.own, h.held, h.known, h.made, h.graphed, h.started⟩

theorem Wired.withEmitted {cfg : PipelineConfig} {ids : List Task} {s : PipelineState} (h : Wired ids s) (key : Key)
    (change : List EmittedRow → List EmittedRow) : Wired ids (s.withEmitted cfg key change) :=
  ⟨h.unattached, h.given, h.queued, h.results, h.own, h.held, h.known, h.made, h.graphed, h.started⟩

theorem Wired.tellCancel {cfg : PipelineConfig} {ids : List Task} {s : PipelineState} (h : Wired ids s)
    (env : PipelineEnv) (key : Key) : Wired ids (s.tellCancel cfg env key) := by
  unfold PipelineState.tellCancel
  dsimp only
  have cancelled := h.withQueue (cfg := cfg) env (h.given.cancel (queueEnv_closed cfg s env _ _ _) key)
  split
  · exact (cancelled.withNotices _ _).readNotices key
  · exact cancelled

theorem Wired.cancelTask {cfg : PipelineConfig} {ids : List Task} {s : PipelineState} (h : Wired ids s)
    (env : PipelineEnv) (key : Key) (reason : String) : Wired ids (s.cancelTask cfg env key reason cause).1 :=
  cancelTask_induct (Wired ids ·) h fun c =>
    (show Wired ids { s with cancels := c } from
      ⟨h.unattached, h.given, h.queued, h.results, h.own, h.held, h.known, h.made, h.graphed, h.started⟩).tellCancel
      env key

theorem Wired.cancelOne {cfg : PipelineConfig} {ids : List Task} {s : PipelineState} (h : Wired ids s)
    (env : PipelineEnv) (key : Key) : Wired ids (s.cancelOne cfg env key) :=
  h.cancelTask env key unawaitedReason

theorem Wired.cancelEach {cfg : PipelineConfig} {ids : List Task} (env : PipelineEnv) :
    ∀ (keys : List Key) (s : PipelineState), Wired ids s → Wired ids (keys.foldl (PipelineState.cancelOne cfg env) s) := by
  intro keys
  induction keys with
  | nil => intro s h; exact h
  | cons key rest ih => intro s h; exact ih _ (h.cancelOne env key)

theorem newer_nil (keys : List Key) : newer [] keys = keys.reverse := by
  simp [newer]

/-- A call of the driver that gives the queue no key and queues none, keeps the keys of the results it
was given and keeps them the tasks' own, with what the run gives the queue of it: the cancels. -/
theorem Wired.drive {cfg : PipelineConfig} {ids : List Task} {s : PipelineState} (h : Wired ids s)
    (env : PipelineEnv) {driver : FlowDriverState} (sent : driver.sent = s.driver.sent)
    (attached : s.driver.attached = true → driver.attached = true)
    (queuedKeys : driver.queuedKeys = s.driver.queuedKeys) (keys : driver.resultKeys.Perm s.driver.resultKeys)
    (own : driver.OwnResults) (made : List Task := []) : Wired ids (s.drive cfg env driver made) := by
  unfold PipelineState.drive
  dsimp only
  have none : (made.filter fun task => (newer s.driver.sent driver.sent).contains task.key) = [] := by
    rw [sent, newer_same]; simp
  rw [none]
  have unattached : driver.attached = false → driver.sent = [] := fun loose => by
    rw [sent]
    cases was : s.driver.attached
    · exact h.unattached was
    · rw [attached was] at loose; cases loose
  have moved : Wired ids ((s.withDriver cfg env driver : PipelineState).withQueue cfg env (extend
      ((s.withDriver cfg env driver : PipelineState).queueEnv cfg env) s.queue [])) :=
    wired_withQueue (s := (s.withDriver cfg env driver)) env unattached (keys.trans h.results) own
      (by rw [queuedKeys]; exact h.held) (by rw [queuedKeys]; exact h.known) h.made h.graphed h.started
      (by rw [sent]; exact h.given) (List.suffix_refl _) (by rw [sent]; exact h.queued)
  exact Wired.cancelEach env _ _ moved

/-- A call of the driver that gives the queue no key, queues none, and leaves the results it gave and
keeps as they were. -/
theorem Wired.driveSame {cfg : PipelineConfig} {ids : List Task} {s : PipelineState} (h : Wired ids s)
    (env : PipelineEnv) {driver : FlowDriverState} (sent : driver.sent = s.driver.sent)
    (queuedKeys : driver.queuedKeys = s.driver.queuedKeys)
    (grows : FlowDriverState.Grows s.driver driver) (same : FlowDriverState.SameRows s.driver driver) :
    Wired ids (s.drive cfg env driver) :=
  h.drive env sent grows.attached queuedKeys (List.Perm.of_eq same.resultKeys) (same.ownResults h.own)

/-- A task call the graph takes: the run keeps the task `task_of` makes, the driver queues the key of
the task the graph holds for it, and, once the driver is attached, the queue accepts the task, for the
queue knows no task of its id, as `uuid4` made it, and holds none of its key, which the graph holds
once; before the attach the driver holds it for the queue. -/
theorem Wired.taskCall {cfg : PipelineConfig} {ids : List Task} {s : PipelineState} (h : Wired ids s)
    (parts : Components cfg s) (env : PipelineEnv) (call : Option FlowCallPath) (decl : Declaration)
    (unit : String) (asked : Option Key) (after : List Key) (params : String) {node : GraphNode}
    (made : s.Creates call decl unit asked after params node) (decided : env.task.graphPart = node.task env.task.id)
    (apart : ((env.task :: ids).map (·.id)).Nodup) :
    Wired (env.task :: ids) (s.taskCall cfg env call decl unit asked after params) := by
  rw [taskCall_called made]
  have nodes := graphCall_ok made
  have key : env.task.key = node.key := by
    have same := congrArg Task.key decided
    exact same
  have frame := FlowDriverState.add_frame s.driver call node.key env.task.cancelUnawaited
  have grows := FlowDriverState.add_grows s.driver call node.key env.task.cancelUnawaited
  have reached := parts.driver
  have queuedAdd := FlowDriverState.add_queuedKeys s.driver call node.key env.task.cancelUnawaited
  have loose := FlowDriverState.add_unattached s.driver call node.key env.task.cancelUnawaited
  have sends := FlowDriverState.add_sent s.driver call node.key env.task.cancelUnawaited
  have once := (reached.add call node.key env.task.cancelUnawaited).sent_once
  generalize (s.graphCall call decl unit asked after params).1 = graph at nodes ⊢
  generalize s.driver.add call node.key env.task.cancelUnawaited = driver at frame grows queuedAdd loose sends once ⊢
  have drawn : ∀ entry ∈ ids, entry ∈ env.task :: ids := fun _ mem => List.mem_cons_of_mem _ mem
  have more : ∀ old ∈ s.graph.nodes, old ∈ graph.nodes := fun old mem => by
    rw [nodes]; exact List.mem_append_left _ mem
  have keys : driver.resultKeys = s.driver.resultKeys := frame.resultKeys
  have own : driver.OwnResults := frame.ownResults h.own
  -- The driver queued the key of the new task: it did before, or it does now.
  have nodeQueued : node.key ∈ driver.queuedKeys := by
    rcases queuedAdd with ⟨same, known⟩ | fresh
    · rw [same]
      rcases known with queued | given
      · exact queued
      · obtain ⟨result, held, its⟩ : ∃ result ∈ s.driver.done, result.key = node.key := by
          unfold FlowDriverState.isDone at given
          simpa using given
        rw [← its]
        exact sent_queued reached (h.resultKeys_sent (by
          unfold FlowDriverState.resultKeys
          exact List.mem_append_left _ (List.mem_append_left _ (reached.done_given result held))))
    · rw [fresh]; exact List.mem_append_right _ List.mem_cons_self
  have held : ∀ other ∈ graph.nodes, other.key ∈ driver.queuedKeys := by
    intro other mem
    rw [nodes] at mem
    rcases List.mem_append.mp mem with old | new
    · rcases queuedAdd with ⟨same, _⟩ | fresh
      · rw [same]; exact h.held other old
      · rw [fresh]; exact List.mem_append_left _ (h.held other old)
    · simp only [List.mem_singleton] at new
      rw [new]
      exact nodeQueued
  have known : ∀ k ∈ driver.queuedKeys, k ∈ graph.nodes.map (·.key) := by
    intro k mem
    have graphKey : ∀ k ∈ s.graph.nodes.map (·.key), k ∈ graph.nodes.map (·.key) := fun k mem => by
      obtain ⟨n, inGraph, its⟩ := List.mem_map.mp mem
      exact List.mem_map.mpr ⟨n, more n inGraph, its⟩
    rcases queuedAdd with ⟨same, _⟩ | fresh
    · rw [same] at mem; exact graphKey k (h.known k mem)
    · rw [fresh] at mem
      rcases List.mem_append.mp mem with old | new
      · exact graphKey k (h.known k old)
      · simp only [List.mem_singleton] at new
        rw [new, nodes]
        exact List.mem_map.mpr ⟨node, List.mem_append_right _ List.mem_cons_self, rfl⟩
  have madeIs : env.task :: s.made = env.task :: ids := by rw [h.made]
  have graphed : ∀ task ∈ env.task :: ids, ∃ n ∈ graph.nodes, task.graphPart = n.task task.id := by
    intro task mem
    rcases List.mem_cons.mp mem with rfl | old
    · exact ⟨node, by rw [nodes]; exact List.mem_append_right _ List.mem_cons_self, decided⟩
    · obtain ⟨n, inGraph, its⟩ := h.graphed task old
      exact ⟨n, more n inGraph, its⟩
  have widened : ∀ task, Made s.graph ids s.driver.sent task →
      Made graph (env.task :: ids) driver.sent task :=
    fun task made => made.mono more drawn fun _ mem => grows.sent.subset mem
  have unattached : driver.attached = false → driver.sent = [] := by
    intro free
    cases was : s.driver.attached
    · rw [(loose was).2]; exact h.unattached was
    · rw [grows.attached was] at free; cases free
  unfold PipelineState.drive
  dsimp only
  cases was : s.driver.attached
  · -- Before the attach the driver holds the task for the queue: the queue is given nothing.
    have same := (loose was).2
    have none : ([env.task].filter fun task => (newer s.driver.sent driver.sent).contains task.key) = [] := by
      rw [same, newer_same]; rfl
    rw [none]
    have moved : Wired (env.task :: ids)
        ((({ s with graph := graph, made := env.task :: s.made } : PipelineState).withDriver cfg env driver).withQueue
          cfg env s.queue) :=
      wired_withQueue (s := (({ s with graph := graph, made := env.task :: s.made } : PipelineState).withDriver cfg env
        driver)) env unattached (by rw [keys]; exact h.results) own held known madeIs graphed h.started
        (h.given.mono widened) (List.suffix_refl _) (by rw [same]; exact h.queued)
    exact Wired.cancelEach env _ _ moved
  · rcases sends was with ⟨same, _⟩ | fresh
    · -- The key was given to the queue before: the queue is given nothing.
      have none : ([env.task].filter fun task => (newer s.driver.sent driver.sent).contains task.key) = [] := by
        rw [same, newer_same]; rfl
      rw [none]
      have moved : Wired (env.task :: ids)
          ((({ s with graph := graph, made := env.task :: s.made } : PipelineState).withDriver cfg env driver).withQueue
            cfg env s.queue) :=
        wired_withQueue (s := (({ s with graph := graph, made := env.task :: s.made } : PipelineState).withDriver cfg env
          driver)) env unattached (by rw [keys]; exact h.results) own held known madeIs graphed h.started
          (h.given.mono widened) (List.suffix_refl _) (by rw [same]; exact h.queued)
      exact Wired.cancelEach env _ _ moved
    · -- The key is new to the queue: the queue accepts the task.
      have one : ([env.task].filter fun task => (newer s.driver.sent driver.sent).contains task.key) = [env.task] := by
        rw [fresh, newer_cons]
        simp [key]
      rw [one]
      have ok : Made graph (env.task :: ids) driver.sent env.task :=
        ⟨by rw [fresh, key]; exact List.mem_cons_self, ⟨env.task, List.mem_cons_self, .inl rfl⟩, node,
          by rw [nodes]; exact List.mem_append_right _ List.mem_cons_self, decided⟩
      rw [fresh] at once
      have newId : env.task.id ∉ s.queue.known := by
        intro mem
        obtain ⟨task, ⟨_, called, _⟩, its⟩ := h.given.known _ mem
        obtain ⟨made, drawnId, same | ⟨_, _, started⟩⟩ := called
        · rw [List.map_cons, List.nodup_cons] at apart
          exact apart.1 (List.mem_map.mpr ⟨_, drawnId, by rw [← its, same]⟩)
        · rw [List.map_cons, List.nodup_cons] at apart
          exact apart.1 (List.mem_map.mpr ⟨_, drawnId, by rw [← its, started]; rfl⟩)
      have newKey : env.task.key ∉ s.queue.inflight := by
        intro mem
        obtain ⟨task, ⟨sentKey, _⟩, its⟩ := h.given.inflight _ mem
        rw [its, key] at sentKey
        exact (List.nodup_cons.mp once).1 sentKey
      obtain ⟨keeps, told⟩ := extend_one (queueEnv_closed cfg (({ s with graph := graph, made := env.task :: s.made } :
        PipelineState).withDriver cfg env driver) env _ _ _) (h.given.mono widened) _ ok newId newKey
      have moved : Wired (env.task :: ids)
          ((({ s with graph := graph, made := env.task :: s.made } : PipelineState).withDriver cfg env driver).withQueue
            cfg env (extend ((({ s with graph := graph, made := env.task :: s.made } : PipelineState).withDriver cfg env
              driver).queueEnv cfg env) s.queue [env.task])) := by
        refine wired_withQueue (s := (({ s with graph := graph, made := env.task :: s.made } : PipelineState).withDriver
          cfg env driver)) env unattached (by rw [keys]; exact h.results) own held known madeIs graphed h.started keeps.1
          keeps.2 ?_
        intro other mem
        rw [fresh] at mem
        rcases List.mem_cons.mp mem with rfl | old
        · exact ⟨env.task, key, told⟩
        · exact (h.queued other old).imp fun _ ⟨its, seen⟩ => ⟨its, keeps.2.subset seen⟩
      exact Wired.cancelEach env _ _ moved

/-- Tasks of ids the queue does not know and of keys not in flight, no two of one id or of one key,
given to a queue that holds only tasks `P` accepts: each is accepted, and the log tells of each as
queued. -/
theorem extend_each {P : Task → Prop} {env : QueueEnv} (closed : env.Closed P) :
    ∀ (tasks : List Task) (q : QueueState),
      q.Given (fun task => P task ∧ ∀ t ∈ tasks, task.id ≠ t.id ∧ task.key ≠ t.key) → (∀ t ∈ tasks, P t) →
      (tasks.map (·.id)).Nodup → (tasks.map (·.key)).Nodup →
      QueueState.Keeps P q (extend env q tasks) ∧ ∀ t ∈ tasks, QueueEvent.queued t ∈ (extend env q tasks).log := by
  intro tasks
  induction tasks with
  | nil =>
    intro q h _ _ _
    exact ⟨⟨h.mono fun _ ok => ok.1, List.suffix_refl _⟩, fun _ mem => nomatch mem⟩
  | cons task rest ih =>
    intro q h all ids keys
    rw [List.map_cons, List.nodup_cons] at ids keys
    let P' : Task → Prop := fun x => P x ∧ ∀ t ∈ rest, x.id ≠ t.id ∧ x.key ≠ t.key
    have closed' : env.Closed P' :=
      ⟨closed.followUp, fun x ok atStart => ⟨closed.started x ok.1 atStart, ok.2⟩⟩
    have newId : task.id ∉ q.known := by
      intro mem
      obtain ⟨x, ⟨_, apart⟩, its⟩ := h.known _ mem
      exact (apart task List.mem_cons_self).1 its
    have newKey : task.key ∉ q.inflight := by
      intro mem
      obtain ⟨x, ⟨_, apart⟩, its⟩ := h.inflight _ mem
      exact (apart task List.mem_cons_self).2 its
    have ok : P' task := ⟨all task List.mem_cons_self, fun t mem =>
      ⟨fun same => ids.1 (List.mem_map.mpr ⟨t, mem, same.symm⟩),
        fun same => keys.1 (List.mem_map.mpr ⟨t, mem, same.symm⟩)⟩⟩
    have h' : q.Given P' := h.mono fun x okX => ⟨okX.1, fun t mem => okX.2 t (List.mem_cons_of_mem _ mem)⟩
    obtain ⟨accepted, added, told⟩ := h'.add closed' task ok newId newKey
    have known : q.known.contains task.id = false := by simpa using newId
    have parts : Contraagent.add env q task = ((Contraagent.add env q task).1, true) := by
      rw [← accepted]
    have unfolded : extend env q (task :: rest) = extend env (Contraagent.add env q task).1 rest := by
      conv => lhs; unfold Contraagent.extend
      rw [known]
      simp only [Bool.false_eq_true, ↓reduceIte]
      rw [parts]
    rw [unfolded]
    obtain ⟨keeps, queued⟩ := ih _ added.1 (fun t mem => all t (List.mem_cons_of_mem _ mem)) ids.2 keys.2
    refine ⟨⟨keeps.1, added.2.trans keeps.2⟩, fun t mem => ?_⟩
    rcases List.mem_cons.mp mem with rfl | old
    · exact keeps.2.subset told
    · exact queued t old

/-- Before the attach, the queue takes the task each task call made of a key of the driver's outbox, in
the order the calls made them: it knows no task then, and the tasks are of ids and keys no two alike, so
it accepts each, and its log tells of each as queued. -/
theorem Wired.attach_extend {cfg : PipelineConfig} {ids : List Task} {s : PipelineState} (h : Wired ids s)
    (env : PipelineEnv) (apart : (ids.map (·.id)).Nodup) (keysApart : (ids.map (·.key)).Nodup)
    (loose : s.driver.attached = false) :
    QueueState.Keeps (Made s.graph ids (s.driver.attach).sent) s.queue
        (extend ((s.withDriver cfg env s.driver.attach).queueEnv cfg env) s.queue
          (ids.reverse.filter fun task => s.driver.outbox.contains task.key))
      ∧ ∀ t ∈ ids, t.key ∈ s.driver.outbox → QueueEvent.queued t ∈ (extend
          ((s.withDriver cfg env s.driver.attach).queueEnv cfg env) s.queue
          (ids.reverse.filter fun task => s.driver.outbox.contains task.key)).log := by
  have none := h.unattached loose
  have sentIs : (s.driver.attach).sent = s.driver.outbox.reverse := by
    simp [FlowDriverState.attach, none]
  let L := ids.reverse.filter fun task => s.driver.outbox.contains task.key
  have inL : ∀ t ∈ L, t ∈ ids ∧ t.key ∈ s.driver.outbox := by
    intro t mem
    have := List.mem_filter.mp mem
    exact ⟨List.mem_reverse.mp this.1, by simpa using this.2⟩
  have madeL : ∀ t ∈ L, Made s.graph ids (s.driver.attach).sent t := by
    intro t mem
    obtain ⟨inIds, inBox⟩ := inL t mem
    exact ⟨by rw [sentIs]; exact List.mem_reverse.mpr inBox, ⟨t, inIds, .inl rfl⟩, h.graphed t inIds⟩
  have sub : L.Sublist ids.reverse := List.filter_sublist
  have idsL : (L.map (·.id)).Nodup :=
    (sub.map _).nodup (by rw [List.map_reverse]; exact (List.reverse_perm _).nodup_iff.mpr apart)
  have keysL : (L.map (·.key)).Nodup :=
    (sub.map _).nodup (by rw [List.map_reverse]; exact (List.reverse_perm _).nodup_iff.mpr keysApart)
  have empty : s.queue.Given fun task => Made s.graph ids (s.driver.attach).sent task
      ∧ ∀ t ∈ L, task.id ≠ t.id ∧ task.key ≠ t.key :=
    h.given.mono fun task made => by rw [none] at made; exact absurd made.1 (List.not_mem_nil)
  obtain ⟨keeps, told⟩ := extend_each (queueEnv_closed cfg (s.withDriver cfg env s.driver.attach) env s.graph ids
    (s.driver.attach).sent) L s.queue empty madeL idsL keysL
  exact ⟨keeps, fun t mem box => told t (List.mem_filter.mpr ⟨List.mem_reverse.mpr mem, by simpa using box⟩)⟩

/-- The attach of the driver to the queue: the driver gives the queue the keys it queued before, and
the run gives the queue the task each task call made of them, in the order the calls made them; the
queue knows no task then, and the tasks are of ids and keys no two alike, so it accepts each. -/
theorem Wired.attach {cfg : PipelineConfig} {ids : List Task} {s : PipelineState} (h : Wired ids s)
    (parts : Components cfg s) (env : PipelineEnv) (apart : (ids.map (·.id)).Nodup)
    (keysApart : (ids.map (·.key)).Nodup) (drawn : ∀ k ∈ s.graph.nodes.map (·.key), ∃ t ∈ ids, t.key = k) :
    Wired ids (s.attach cfg env) := by
  have reached := parts.driver
  have keysOnce := reached.keys
  unfold PipelineState.attach
  cases was : s.driver.attached
  · -- The queue holds nothing yet: it takes the task of each key of the outbox.
    have none := h.unattached was
    obtain ⟨keeps, told⟩ := h.attach_extend (cfg := cfg) env apart keysApart was
    unfold PipelineState.drive
    dsimp only
    have sentIs : (s.driver.attach).sent = s.driver.outbox.reverse := by
      simp [FlowDriverState.attach, none]
    have newSent : newer s.driver.sent (s.driver.attach).sent = s.driver.outbox := by
      rw [sentIs, none, newer_nil, List.reverse_reverse]
    rw [newSent, h.made]
    have moved : Wired ids ((s.withDriver cfg env s.driver.attach).withQueue cfg env
        (extend ((s.withDriver cfg env s.driver.attach).queueEnv cfg env) s.queue
          (ids.reverse.filter fun task => s.driver.outbox.contains task.key))) := by
      refine wired_withQueue (s := s.withDriver cfg env s.driver.attach) env
        (fun free => by simp [FlowDriverState.attach] at free) h.results h.own h.held h.known
        h.made h.graphed h.started keeps.1 keeps.2 ?_
      intro key mem
      change key ∈ (s.driver.attach).sent at mem
      rw [sentIs] at mem
      have box := List.mem_reverse.mp mem
      have queuedKey : key ∈ s.driver.queuedKeys := by
        rw [← keysOnce.sent]; exact List.mem_append_right _ box
      obtain ⟨t, inIds, its⟩ := drawn key (h.known key queuedKey)
      exact ⟨t, its, told t inIds (by rw [its]; exact box)⟩
    exact Wired.cancelEach env _ _ moved
  · -- Attached already: the outbox is empty, and the attach gives the queue nothing.
    have outbox := keysOnce.attached was
    have sent : (s.driver.attach).sent = s.driver.sent := by
      simp [FlowDriverState.attach, outbox]
    exact h.drive env sent (fun _ => rfl) rfl (List.Perm.refl _) h.own s.made.reverse

/-- A task call the graph refuses changes the graph's record only. -/
theorem Wired.refused {cfg : PipelineConfig} {ids : List Task} {s : PipelineState} (h : Wired ids s)
    (env : PipelineEnv) (call : Option FlowCallPath) (decl : Declaration) (unit : String) (asked : Option Key)
    (after : List Key) (params : String) {why : GraphRefusal}
    (refused : (s.graphCall call decl unit asked after params).2 = .error why) :
    Wired ids (s.taskCall cfg env call decl unit asked after params) := by
  rw [taskCall_refused refused]
  have nodes := graphCall_error refused
  refine ⟨h.unattached, ?_, h.queued, h.results, h.own, ?_, ?_, h.made, ?_, h.started⟩
  · exact h.given.mono fun task made => made.mono (fun old mem => by rw [nodes]; exact mem) (fun _ mem => mem)
      (fun _ mem => mem)
  · intro node mem
    rw [nodes] at mem
    exact h.held node mem
  · intro key mem
    show key ∈ (s.graphCall call decl unit asked after params).1.nodes.map (·.key)
    rw [nodes]
    exact h.known key mem
  · intro task mem
    show ∃ node ∈ (s.graphCall call decl unit asked after params).1.nodes, _
    rw [nodes]
    exact h.graphed task mem

/-- The queue's poll: a key keeps its `polled` entry, and the driver may keep a row. -/
theorem Wired.poll {cfg : PipelineConfig} {ids : List Task} {s : PipelineState} (h : Wired ids s) (key : Key) :
    Wired ids (s.poll cfg key) := by
  unfold PipelineState.poll
  split
  · exact h
  · rename_i count entry
    split
    · have kept : (s.driver.emitted key).sent = s.driver.sent ∧ (s.driver.emitted key).attached = s.driver.attached
          ∧ (s.driver.emitted key).queuedKeys = s.driver.queuedKeys := by
        unfold FlowDriverState.emitted
        split <;> exact ⟨rfl, rfl, rfl⟩
      refine ⟨by rw [kept.2.1, kept.1]; exact h.unattached, by rw [kept.1]; exact h.given, by rw [kept.1]; exact h.queued,
        ?_, FlowDriverState.ownResults_emitted h.own key, by rw [kept.2.2]; exact h.held, by rw [kept.2.2]; exact h.known,
        h.made, h.graphed, fun other has => ?_⟩
      · exact (List.Perm.of_eq (FlowDriverState.emitted_resultKeys s.driver key)).trans h.results
      · simp only [PipelineState.withPolled, lookup_set] at has
        by_cases same : other = key
        · rw [same]
          exact h.started key (by rw [entry]; rfl)
        · simp only [same, ↓reduceIte] at has
          exact h.started other has
    · exact h

/-- A state whose queue is empty, whose driver holds nothing, whose graph holds no task, in which the
run keeps no task made and no key has a `polled` entry. -/
theorem wired_fresh (s : PipelineState) (queue : s.queue = {}) (driver : s.driver = {})
    (graph : s.graph = {}) (made : s.made = []) (polled : s.polled = []) : Wired [] s := by
  refine ⟨(fun _ => by rw [driver]), ?_, ?_, ?_, ?_, ?_, ?_, made, (fun _ mem => nomatch mem), ?_⟩
  · rw [queue]; exact QueueState.given_empty _
  · intro key mem
    rw [driver] at mem
    cases mem
  · rw [queue, driver]
    simp [FlowDriverState.resultKeys, finishedKeys]
  · rw [driver]
    refine ⟨?_, ?_, ?_⟩ <;> intro _ mem <;> cases mem
  · intro node mem
    rw [graph] at mem
    cases mem
  · intro key mem
    rw [driver] at mem
    cases mem
  · intro key has
    rw [polled] at has
    cases has

/-- In every state a run reaches, when the ids `uuid4` made in the current invocation do not
collide, the queue, the driver and the graph are wired as `Wired` says. -/
theorem Reachable.wired {cfg : PipelineConfig} {began : PipelineState} {ids : List Task} {s : PipelineState}
    (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) : Wired ids s := by
  revert apart
  induction h with
  | start => intro _; exact wired_fresh _ rfl rfl rfl rfl rfl
  | @called _ ids s env call decl unit asked after params node reached made decided ih =>
    intro apart
    have old := ih (List.nodup_cons.mp (by simpa using apart) |>.2)
    exact old.taskCall reached.components env call decl unit asked after params made decided apart
  | refused env call decl unit asked after params why _ refused ih =>
    intro apart
    exact (ih apart).refused env call decl unit asked after params refused
  | @createTop _ _ s env _ ih =>
    intro apart
    exact (ih apart).driveSame env (FlowDriverState.create_sent _ _) (FlowDriverState.create_queuedKeys _ _) (FlowDriverState.create_grows _ _)
      (FlowDriverState.create_frame _ _).toSameRows
  | @create _ _ s env up _ _ ih =>
    intro apart
    exact (ih apart).driveSame env (FlowDriverState.create_sent _ _) (FlowDriverState.create_queuedKeys _ _) (FlowDriverState.create_grows _ _)
      (FlowDriverState.create_frame _ _).toSameRows
  | @wait _ _ s env call key reached holds ih =>
    intro apart
    have wired := ih apart
    have queued : key ∈ s.driver.queuedKeys := by
      obtain ⟨node, mem, its⟩ := List.mem_map.mp holds
      rw [← its]
      exact wired.held node mem
    exact wired.driveSame env (FlowDriverState.wait_sent _ _ queued) (FlowDriverState.wait_queuedKeys _ _ queued)
      (FlowDriverState.wait_grows _ _ _)
      (FlowDriverState.wait_frame _ _ _).toSameRows
  | @give _ _ s env _ ih =>
    intro apart
    have wired := ih apart
    exact wired.drive env (FlowDriverState.give_sent _) (FlowDriverState.give_grows _).attached
      (FlowDriverState.give_queuedKeys _) (FlowDriverState.give_resultKeys _) (FlowDriverState.ownResults_give wired.own)
  | @cancelled _ _ s env call _ ih =>
    intro apart
    exact (ih apart).driveSame env rfl rfl (FlowDriverState.cancelled_grows _ _)
      (FlowDriverState.cancelled_frame _ _).toSameRows
  | @ended _ _ s env call how _ ih =>
    intro apart
    exact (ih apart).driveSame env (FlowDriverState.ended_sent _ _ _) (FlowDriverState.ended_queuedKeys _ _ _)
      (FlowDriverState.ended_grows _ _ _)
      (FlowDriverState.ended_frame _ _ _).toSameRows
  | @closeStuck _ _ s env ready _ ih =>
    intro apart
    exact (ih apart).driveSame env (FlowDriverState.closeStuck_sent _ _) (FlowDriverState.closeStuck_queuedKeys _ _)
      (FlowDriverState.closeStuck_grows _ _)
      (FlowDriverState.closeStuck_frame _ _).toSameRows
  | @attach _ ids s env reached ih =>
    intro apart
    have keysOf : (PipelineState.drawn ids).map (·.2) = ids.map (·.key) := by
      simp [PipelineState.drawn, Function.comp_def]
    have keys := reached.keys_drawn
    rw [keysOf] at keys
    refine (ih apart).attach reached.components env apart keys ?_
    intro k mem
    have inDrawn : k ∈ (PipelineState.drawn ids).map (·.2) := by rw [reached.drawn]; exact List.mem_reverse.mpr mem
    rw [keysOf] at inDrawn
    obtain ⟨t, inIds, its⟩ := List.mem_map.mp inDrawn
    exact ⟨t, inIds, its⟩
  | @endStuck _ _ s env ready _ ih =>
    intro apart
    exact (ih apart).driveSame env (FlowDriverState.endStuck_sent _ _) (FlowDriverState.endStuck_queuedKeys _ _)
      (FlowDriverState.endStuck_grows _ _)
      (FlowDriverState.endStuck_frame _ _).toSameRows
  | @cancelRest _ _ s env _ ih =>
    intro apart
    exact (ih apart).driveSame env rfl rfl (FlowDriverState.Grows.same rfl rfl rfl) ⟨rfl, rfl, rfl, rfl, rfl, rfl⟩
  | @closeRest _ _ s env _ ih =>
    intro apart
    exact (ih apart).driveSame env (FlowDriverState.closeEach_sent _ _) (FlowDriverState.closeEach_queuedKeys _ _)
      (FlowDriverState.closeEach_grows _ _)
      (FlowDriverState.closeEach_frame _ _).toSameRows
  | @iterate _ _ s env call key reached holds ih =>
    intro apart
    have wired := ih apart
    have queued : key ∈ s.driver.queuedKeys := by
      obtain ⟨node, mem, its⟩ := List.mem_map.mp holds
      rw [← its]
      exact wired.held node mem
    exact wired.driveSame env (FlowDriverState.iterate_sent _ _ queued) (FlowDriverState.iterate_queuedKeys _ _ queued)
      (FlowDriverState.iterate_grows _ _ _)
      (FlowDriverState.iterate_frame _ _ _).1
  | @nextRow _ _ s env call id _ ih =>
    intro apart
    exact (ih apart).driveSame env (FlowDriverState.nextRow_sent _ _ _) (FlowDriverState.nextRow_queuedKeys _ _ _)
      (FlowDriverState.nextRow_grows _ _ _)
      (FlowDriverState.nextRow_frame _ _ _).toSameRows
  | @closeRows _ _ s env id _ ih =>
    intro apart
    exact (ih apart).driveSame env (FlowDriverState.closeRows_sent _ _) (FlowDriverState.closeRows_queuedKeys _ _)
      (FlowDriverState.closeRows_grows _ _)
      (FlowDriverState.closeRows_frame _ _).toSameRows
  | @arrivals _ _ s env call sources reached holds ih =>
    intro apart
    have wired := ih apart
    have known : ∀ source ∈ sources, source.ofTask = true → ∀ key, s.driver.sourceKey source = some key →
        key ∈ s.driver.queuedKeys ∨ s.driver.isDone key = true := by
      intro source mem task key keyed
      cases source with
      | rows i => exact reached.components.driver.rows_known i key keyed
      | result k =>
        simp only [FlowDriverState.sourceKey, Option.some.injEq] at keyed
        subst keyed
        obtain ⟨node, nodeMem, its⟩ := List.mem_map.mp (holds (.result k) mem)
        refine Or.inl ?_
        rw [← its]
        exact wired.held node nodeMem
      | outcome k place => cases task
      | deadline c n => cases task
      | asks k =>
        simp only [FlowDriverState.sourceKey, Option.some.injEq] at keyed
        subst keyed
        obtain ⟨node, nodeMem, its⟩ := List.mem_map.mp (holds (.asks k) mem)
        refine Or.inl ?_
        rw [← its]
        exact wired.held node nodeMem
    exact wired.driveSame env (FlowDriverState.arrivals_sent _ _ _ _ _ known)
      (FlowDriverState.arrivals_queuedKeys _ _ _ _ _ known) (FlowDriverState.arrivals_grows _ _ _ _ _)
      (FlowDriverState.arrivals_frame _ _ _ _ _).toSameRows
  | @addSource _ _ s env id source reached holds ih =>
    intro apart
    have wired := ih apart
    have known : source.ofTask = true → ∀ key, s.driver.sourceKey source = some key →
        key ∈ s.driver.queuedKeys ∨ s.driver.isDone key = true := by
      intro task key keyed
      cases source with
      | rows i => exact reached.components.driver.rows_known i key keyed
      | result k =>
        simp only [FlowDriverState.sourceKey, Option.some.injEq] at keyed
        subst keyed
        obtain ⟨node, nodeMem, its⟩ := List.mem_map.mp (show k ∈ s.graph.nodes.map (·.key) from holds)
        refine Or.inl ?_
        rw [← its]
        exact wired.held node nodeMem
      | outcome k place => cases task
      | deadline c n => cases task
      | asks k =>
        simp only [FlowDriverState.sourceKey, Option.some.injEq] at keyed
        subst keyed
        obtain ⟨node, nodeMem, its⟩ := List.mem_map.mp (show k ∈ s.graph.nodes.map (·.key) from holds)
        refine Or.inl ?_
        rw [← its]
        exact wired.held node nodeMem
    exact wired.driveSame env (FlowDriverState.addSource_sent _ _ _ known).1
      (FlowDriverState.addSource_sent _ _ _ known).2.1 (FlowDriverState.addSource_grows _ _ _)
      (FlowDriverState.addSource_frame _ _ _).toSameRows
  | @nextArrival _ _ s env call id _ ih =>
    intro apart
    exact (ih apart).driveSame env (FlowDriverState.nextArrival_sent _ _ _ _) (FlowDriverState.nextArrival_queuedKeys _ _ _ _)
      (FlowDriverState.nextArrival_grows _ _ _ _)
      (FlowDriverState.nextArrival_frame _ _ _ _).toSameRows
  | @closeArrivals _ _ s env id _ ih =>
    intro apart
    exact (ih apart).driveSame env (FlowDriverState.closeArrivals_grows _ _).2
      (FlowDriverState.closeArrivals_queuedKeys _ _) (FlowDriverState.closeArrivals_grows _ _).1
      (FlowDriverState.closeArrivals_frame _ _).toSameRows
  | @started _ _ s env key _ _ ih =>
    intro apart
    exact (ih apart).driveSame env rfl rfl (FlowDriverState.Grows.same rfl rfl rfl)
      (FlowDriverState.started_frame _ _).toSameRows
  | @pass _ _ s env _ ih =>
    intro apart
    have wired := ih apart
    exact wired.withQueue env (wired.given.pass (queueEnv_closed cfg s env _ _ _) cfg.queue env.now)
  | @done _ _ s env id outcome waitS _ own _ _ _ _ _ ih =>
    intro apart
    have wired := ih apart
    exact wired.withQueue env (wired.given.done (queueEnv_closed cfg s env _ _ _) cfg.queue env.now id outcome waitS own)
  | @giveUp _ _ s env _ ih =>
    intro apart
    have wired := ih apart
    exact wired.withQueue env (wired.given.giveUp (queueEnv_closed cfg s env _ _ _))
  | take key session point _ _ _ ih => intro apart; exact (ih apart).withNotices _ _
  | ask key session _ _ _ ih => intro apart; exact (ih apart).withNotices _ _
  | emit key attempt session _ _ _ ih => intro apart; exact (ih apart).withEmitted _ _
  | poll key _ _ _ ih => intro apart; exact (ih apart).poll key
  | reserve _ _ _ _ ih => intro apart; exact { ih apart with }
  | stop _ ih => intro apart; exact { ih apart with }
  | settle _ _ _ _ ih => intro apart; exact { ih apart with }
  | personNotice key text _ ih => intro apart; exact (ih apart).withNotices _ _
  | notify key id text _ ih =>
    intro apart
    rcases notify_cases cfg _ key id text with is | is <;> rw [is] <;> exact { ih apart with }
  | question key attempt session same _ _ _ ih => intro apart; exact (ih apart).withEmitted _ _
  | pollAsk key written _ _ _ ih => intro apart; exact (ih apart).asksStep (pollAsk_step cfg _ key written)
  | handAnswer key session life number _ _ _ ih => intro apart; exact (ih apart).withNotices _ _
  | answer key number text _ ih => intro apart; exact (ih apart).asksStep (answer_step cfg _ key number text)
  | closeAsked env ready now lost _ ih => intro apart; exact (ih apart).asksStep (closeAsked_step cfg _ env ready now lost)
  | @iterateAsks _ _ s env call key _ _ ih =>
    intro apart
    exact (ih apart).driveSame env rfl rfl (FlowDriverState.Grows.same rfl rfl rfl)
      (FlowDriverState.AsksOnly.frame (FlowDriverState.iterateAsks_only _ _ _)).toSameRows
  | @nextAsk _ _ s env call id _ ih =>
    intro apart
    exact (ih apart).driveSame env rfl rfl (FlowDriverState.Grows.same rfl rfl rfl)
      (FlowDriverState.AsksOnly.frame (FlowDriverState.nextAsk_only _ _ _)).toSameRows
  | @closeAsks _ _ s env id _ ih =>
    intro apart
    exact (ih apart).driveSame env rfl rfl (FlowDriverState.Grows.same rfl rfl rfl)
      (FlowDriverState.AsksOnly.frame (FlowDriverState.closeAsks_only _ _)).toSameRows
  | @awaitOutcome _ _ s env call i note _ _ _ ih =>
    intro apart
    have only := FlowDriverState.awaitOutcome_only s.driver call i note.key (s.knownOutcome cfg i).isSome
    exact (ih apart).driveSame env (by rw [only]) (by rw [only]) (FlowDriverState.Grows.same (by rw [only]) (by rw [only]) (by rw [only]))
      (FlowDriverState.OutcomesOnly.frame only).toSameRows
  | readNotices key _ ih => intro apart; exact (ih apart).readNotices key
  | cancelTask env key reason _ _ ih => intro apart; exact (ih apart).cancelTask env key reason
  | @deadline _ _ s env call seconds inside _ ih =>
    intro apart
    rcases deadline_cases cfg env s call seconds inside with eq | ⟨time, fresh, eq⟩ <;> rw [eq]
    · exact ih apart
    · have only := (FlowDriverState.deadline_only s.driver call time fresh).1
      exact (ih apart).driveSame env (by rw [only]) (by rw [only]) (FlowDriverState.Grows.same (by rw [only]) (by rw [only]) (by rw [only]))
        (FlowDriverState.DeadlineOnly.frame (FlowDriverState.deadline_only _ _ _ _)).toSameRows
  | clock env _ ih =>
    intro apart
    exact (ih apart).driveSame env rfl rfl (FlowDriverState.Grows.same rfl rfl rfl)
      (FlowDriverState.DecidedOnly.frame (FlowDriverState.due_only _ _ _)).toSameRows
  | dueRecorded env _ ih =>
    intro apart
    exact (ih apart).driveSame env rfl rfl (FlowDriverState.Grows.same rfl rfl rfl)
      (FlowDriverState.DecidedOnly.frame (FlowDriverState.due_only _ _ _)).toSameRows
  | resume _ _ => intro _; exact wired_fresh _ rfl rfl rfl rfl rfl

/-! ## The queue holds the graph's tasks, and each key's result reaches the driver once -/

/-- In every state a run reaches, when the ids `uuid4` made in the current invocation do not
collide, every task the queue holds or reports is one the graph made for its key: its kind,
its unit, its key and the tasks it waits for are those a node of the graph of that key
decides (`GraphNode.task`). The graph is one the current invocation's flow builds
(`Built`). -/
theorem Reachable.made_by_graph {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) :
    Built s.graph ∧ s.queue.Given fun task => ∃ node ∈ s.graph.nodes, node.key = task.key
      ∧ task.graphPart = node.task task.id := by
  refine ⟨h.components.graph, (h.wired apart).given.mono fun task made => ?_⟩
  obtain ⟨node, held, its⟩ := made.2.2
  refine ⟨node, held, ?_, its⟩
  have keys : task.graphPart.key = (node.task task.id).key := by rw [its]
  exact keys.symm

/-- Each key's result reaches the driver once at most in an invocation: the keys of the results
the queue gave it, given to the flow code or kept, hold no key twice. -/
theorem Reachable.results_once {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) :
    s.driver.resultKeys.Nodup := by
  have wired := h.wired apart
  refine wired.results.nodup_iff.mpr (finishedKeys_nodup _ h.components.queue.finished_once ?_)
  intro a b ma mb same
  have da := (wired.given.log _ ma).1.2.1.drawn
  have db := (wired.given.log _ mb).1.2.1.drawn
  change (a.task.id, a.task.key) ∈ PipelineState.drawn ids at da
  change (b.task.id, b.task.key) ∈ PipelineState.drawn ids at db
  rw [same] at da
  have pairs := eq_of_nodup_map (·.2) h.keys_drawn da db rfl
  simp only [Prod.mk.injEq] at pairs
  exact pairs.1

/-- Every result given to the flow code counts no row that was not given to it: the driver's
`results_after_rows`, which holds of every record whose queue gave each key's result once. -/
theorem Reachable.results_after_rows {cfg : PipelineConfig} {began : PipelineState} {ids : List Task}
    {s : PipelineState} (h : Reachable cfg began ids s) (apart : (ids.map (·.id)).Nodup) :
    ∀ result ∈ s.driver.done, result.emitted ≤ s.driver.rowsGiven result.key :=
  h.components.driver.results_after_rows (h.results_once apart)

end PipelineState

/-- info: 'Contraagent.PipelineState.Reachable.made_by_graph' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.made_by_graph

/-- info: 'Contraagent.PipelineState.Reachable.results_once' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.results_once

/-- info: 'Contraagent.PipelineState.Reachable.results_after_rows' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms PipelineState.Reachable.results_after_rows

end Contraagent
