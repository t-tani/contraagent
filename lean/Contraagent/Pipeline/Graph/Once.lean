import Contraagent.Pipeline.Graph.Order
import Contraagent.Pipeline.Graph.Nodes

/-!
# A call with `once` creates the task of its key once

Of the description of `Graph.add` with `once=True` (`addOnce`): a call whose key names a task the
graph holds gives that task for the same call and leaves the graph as it was (`addOnce_found`), and
is refused for another call, the graph as it was (`addOnce_other`). In a graph a flow builds, each key
the graph counts tasks under has its first task under the key itself (`Built.basesOk`), so a call with
`once` that finds no task of its key creates it under the key itself, never `<key>~n`. So a second
call with `once` of the same call, from any flow call, gives the task the first gave and leaves the
graph as it was (`Built.addOnce_again`): two such calls make one task, which the queue is given once.
-/

namespace Contraagent

/-- A call with `once` whose key names a task the graph holds, of the same call, gives that task and
leaves the graph as it was. -/
theorem addOnce_found {s : GraphState} {decl : Declaration} {unit : String} {asked : Option Key}
    {after : List Key} {params : String} {node : GraphNode} (found : s.nodes.find? (·.key == baseKey decl unit asked) = some node)
    (same : node.sameCall decl unit after params = true) (call : FlowCallId) :
    addOnce s decl unit asked after call params = (s, .ok node) := by
  unfold addOnce
  simp only [found, same, ↓reduceIte]

/-- A call with `once` whose key names a task the graph holds, of another call, is refused and leaves
the graph as it was. -/
theorem addOnce_other {s : GraphState} {decl : Declaration} {unit : String} {asked : Option Key}
    {after : List Key} {params : String} {node : GraphNode} (found : s.nodes.find? (·.key == baseKey decl unit asked) = some node)
    (other : node.sameCall decl unit after params = false) (call : FlowCallId) :
    addOnce s decl unit asked after call params = (s, .error (.calledOtherwise (baseKey decl unit asked))) := by
  unfold addOnce
  simp only [found, other, Bool.false_eq_true, ↓reduceIte]

/-- Each key the graph counts tasks under (`bases`) counts one task at least, and has its first task
in the graph, under the key itself. -/
def BasesOk (s : GraphState) : Prop :=
  ∀ base owner n, s.bases.lookup base = some (owner, n) → 1 ≤ n ∧ ∃ node ∈ s.nodes, node.key = base

theorem lookup_filter_other {β : Type} (l : List (String × β)) {a b : String} (differ : a ≠ b) :
    (l.filter (·.1 != b)).lookup a = l.lookup a := by
  induction l with
  | nil => rfl
  | cons pair rest ih =>
    obtain ⟨k, v⟩ := pair
    by_cases kb : k = b
    · subst kb
      have : (a == k) = false := by simpa using differ
      simp [List.lookup, this, ih]
    · have keep : (k != b) = true := by simpa using kb
      simp only [List.filter_cons, keep, ↓reduceIte, List.lookup]
      split <;> simp_all

/-- What a task call the graph takes did: the count under the key, the graph with the new task added
after the others, its key the n-th under the key, and what it holds of the call. -/
theorem addTask_ok {s t : GraphState} {decl : Declaration} {unit : String} {asked : Option Key}
    {after : List Key} {call : FlowCallId} {params : String} {node : GraphNode}
    (ok : addTask s decl unit asked after call params = (t, .ok node)) :
    ∃ n laid, countUnder s (baseKey decl unit asked) call = .ok n ∧ laid.nodes = s.nodes ∧ laid.bases = s.bases
      ∧ t = insertNode laid node (baseKey decl unit asked) n
      ∧ node.key = numberedKey (baseKey decl unit asked) n ∧ node.kind = decl.kind ∧ node.unit = unit
      ∧ node.calledAfter = after.eraseDups ∧ node.params = params := by
  unfold addTask at ok
  dsimp only at ok
  split at ok
  · cases ok
  rename_i n counted
  split at ok
  · cases ok
  split at ok
  · cases ok
  rename_i laid taken
  have same : laid.nodes = s.nodes ∧ laid.bases = s.bases := by
    unfold takeLayout at taken
    repeat' split at taken
    all_goals first | (cases taken; exact ⟨rfl, rfl⟩) | cases taken
  split at ok
  · cases ok
  · cases ok
    exact ⟨n, laid, counted, same.1, same.2, rfl, rfl, rfl, rfl, rfl, rfl⟩

/-- A task call the graph refuses leaves its tasks and its counts as they were. -/
theorem addTask_error {s t : GraphState} {decl : Declaration} {unit : String} {asked : Option Key}
    {after : List Key} {call : FlowCallId} {params : String} {why : GraphRefusal}
    (refused : addTask s decl unit asked after call params = (t, .error why)) : t.nodes = s.nodes ∧ t.bases = s.bases := by
  unfold addTask at refused
  dsimp only at refused
  split at refused
  · cases refused; exact ⟨rfl, rfl⟩
  split at refused
  · cases refused; exact ⟨rfl, rfl⟩
  split at refused
  · cases refused; exact ⟨rfl, rfl⟩
  rename_i laid taken
  have same : laid.nodes = s.nodes ∧ laid.bases = s.bases := by
    unfold takeLayout at taken
    repeat' split at taken
    all_goals first | (cases taken; exact ⟨rfl, rfl⟩) | cases taken
  split at refused
  · cases refused; exact same
  · cases refused

theorem insertNode_bases (s : GraphState) (node : GraphNode) (base : String) (n : Nat) :
    (insertNode s node base n).bases = (base, (node.flowCall, n)) :: s.bases.filter (·.1 != base) := by
  unfold insertNode
  dsimp only
  repeat' split
  all_goals rfl

theorem countUnder_ok {s : GraphState} {base : String} {call : FlowCallId} {n : Nat}
    (counted : countUnder s base call = .ok n) :
    (s.bases.lookup base = none ∧ n = 1) ∨ ∃ owner count, s.bases.lookup base = some (owner, count) ∧ n = count + 1 := by
  unfold countUnder at counted
  cases found : s.bases.lookup base with
  | none =>
    rw [found] at counted
    simp only [Option.getD_none, bne_self_eq_false, Bool.false_eq_true, ↓reduceIte] at counted
    cases counted
    exact .inl ⟨rfl, rfl⟩
  | some pair =>
    obtain ⟨owner, count⟩ := pair
    rw [found] at counted
    simp only [Option.getD_some] at counted
    split at counted
    · cases counted
    · cases counted
      exact .inr ⟨owner, count, rfl, rfl⟩

theorem basesOk_addTask {s : GraphState} (h : BasesOk s) (decl : Declaration) (unit : String) (asked : Option Key)
    (after : List Key) (call : FlowCallId) (params : String) : BasesOk (addTask s decl unit asked after call params).1 := by
  cases result : addTask s decl unit asked after call params with
  | mk t answer =>
    cases answer with
    | error why =>
      obtain ⟨nodes, bases⟩ := addTask_error result
      intro base owner n found
      rw [bases] at found
      obtain ⟨pos, node, mem, key⟩ := h base owner n found
      exact ⟨pos, node, by rw [nodes]; exact mem, key⟩
    | ok node =>
      obtain ⟨n, laid, counted, nodes, bases, is, key, _⟩ := addTask_ok result
      dsimp only
      rw [is]
      intro b owner m found
      rw [insertNode_bases] at found
      rw [insertNode_nodes, nodes]
      by_cases same : b = baseKey decl unit asked
      · subst same
        simp only [List.lookup, beq_self_eq_true, Option.some.injEq, Prod.mk.injEq] at found
        obtain ⟨_, rfl⟩ := found
        rcases countUnder_ok counted with ⟨_, one⟩ | ⟨o, count, earlier, more⟩
        · refine ⟨by omega, node, List.mem_append_right _ (List.mem_singleton_self _), ?_⟩
          rw [key, one]
          rfl
        · obtain ⟨pos, first, mem, firstKey⟩ := h _ o count earlier
          exact ⟨by omega, first, List.mem_append_left _ mem, firstKey⟩
      · have differ : (b == baseKey decl unit asked) = false := by simpa using same
        simp only [List.lookup, differ] at found
        rw [lookup_filter_other _ same, bases] at found
        obtain ⟨pos, first, mem, firstKey⟩ := h b owner m found
        exact ⟨pos, first, List.mem_append_left _ mem, firstKey⟩

theorem basesOk_addOnce {s : GraphState} (h : BasesOk s) (decl : Declaration) (unit : String) (asked : Option Key)
    (after : List Key) (call : FlowCallId) (params : String) : BasesOk (addOnce s decl unit asked after call params).1 := by
  unfold addOnce
  dsimp only
  split
  · split <;> exact h
  · exact basesOk_addTask h decl unit asked after call params

/-- In a graph a flow builds, each key it counts tasks under has its first task under the key itself. -/
theorem Built.basesOk {s : GraphState} (built : Built s) : BasesOk s := by
  induction built with
  | empty => intro base owner n found; simp at found
  | called s decl unit asked after call _ ih => exact basesOk_addTask ih decl unit asked after call ""
  | calledOnce s decl unit asked after call params _ ih => exact basesOk_addOnce ih decl unit asked after call params

/-- Two calls with `once` of one key, the same call, make one task. In a graph a flow builds, a call with
`once` that the graph takes, and a second one of the same call from any flow call, give the same task, and
the second leaves the graph as the first left it. -/
theorem Built.addOnce_again {s t : GraphState} {decl : Declaration} {unit : String} {asked : Option Key}
    {after : List Key} {call : FlowCallId} {params : String} {node : GraphNode} (built : Built s)
    (first : addOnce s decl unit asked after call params = (t, .ok node)) (again : FlowCallId) :
    addOnce t decl unit asked after again params = (t, .ok node) := by
  unfold addOnce at first
  dsimp only at first
  split at first
  · rename_i found_node found
    split at first
    · rename_i same
      cases first
      exact addOnce_found found same again
    · cases first
  · rename_i none_
    obtain ⟨n, laid, counted, nodes, _, is, key, kind, unitEq, calledAfter, paramsEq⟩ := addTask_ok first
    have one : n = 1 := by
      rcases countUnder_ok counted with ⟨_, one⟩ | ⟨owner, count, found, _⟩
      · exact one
      · obtain ⟨_, other, mem, otherKey⟩ := built.basesOk _ owner count found
        exfalso
        have := List.find?_eq_none.mp none_ other mem
        simp [otherKey] at this
    have keyBase : node.key = baseKey decl unit asked := by rw [key, one]; rfl
    have findNode : t.nodes.find? (·.key == baseKey decl unit asked) = some node := by
      rw [is, insertNode_nodes, nodes, List.find?_append, none_]
      simp [keyBase]
    have same : node.sameCall decl unit after params = true := by
      simp [GraphNode.sameCall, kind, unitEq, calledAfter, paramsEq]
    exact addOnce_found findNode same again

/-- info: 'Contraagent.Built.addOnce_again' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Built.addOnce_again

end Contraagent
