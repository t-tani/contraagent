import Contraagent.Pipeline.Graph.Order
import Contraagent.Pipeline.Graph.Nodes

/-!
# A key names one task

Of the description of `Graph.add` (`addCall`): a call whose options give a key takes it by the key
(`addKeyed`). A call whose key names a task the graph holds gives that task for the same call and
leaves the graph as it was (`addKeyed_found`), and is refused for another call, the graph as it was
(`addKeyed_other`). In a graph a flow builds, each key the graph counts tasks under has its first task
under the key itself (`Built.basesOk`), so a call by its key that finds no task of its key creates it
under the key itself, never `<key>~n`. So a second call by the key of the same call, from any flow
call, gives the task the first gave and leaves the graph as it was (`Built.addKeyed_again`): two such
calls make one task, which the queue is given once. A call the graph takes creates a task of a key it
did not hold, or gives a task it holds and leaves the graph as it was (`addCall_created`,
`addCall_found`).
-/

namespace Contraagent

/-- A call by its key whose key names a task the graph holds, of the same call, gives that task and
leaves the graph as it was. -/
theorem addKeyed_found {s : GraphState} {decl : Declaration} {unit : String} {asked : Option Key}
    {after : List Key} {params : String} {node : GraphNode} (found : s.nodes.find? (·.key == baseKey decl unit asked) = some node)
    (same : node.sameCall decl unit asked after params = true) (call : FlowCallId) :
    addKeyed s decl unit asked after call params = (s, .ok node) := by
  unfold addKeyed
  simp only [found, same, ↓reduceIte]

/-- A call by its key whose key names a task the graph holds, of another call, is refused and leaves
the graph as it was. -/
theorem addKeyed_other {s : GraphState} {decl : Declaration} {unit : String} {asked : Option Key}
    {after : List Key} {params : String} {node : GraphNode} (found : s.nodes.find? (·.key == baseKey decl unit asked) = some node)
    (other : node.sameCall decl unit asked after params = false) (call : FlowCallId) :
    addKeyed s decl unit asked after call params = (s, .error (.calledOtherwise (baseKey decl unit asked))) := by
  unfold addKeyed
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
      ∧ node.calledAfter = after.eraseDups ∧ node.params = params ∧ node.keyed = keyGiven asked := by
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
    exact ⟨n, laid, counted, same.1, same.2, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩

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

theorem basesOk_addKeyed {s : GraphState} (h : BasesOk s) (decl : Declaration) (unit : String) (asked : Option Key)
    (after : List Key) (call : FlowCallId) (params : String) : BasesOk (addKeyed s decl unit asked after call params).1 := by
  unfold addKeyed
  dsimp only
  split
  · split <;> exact h
  · exact basesOk_addTask h decl unit asked after call params

theorem basesOk_addCall {s : GraphState} (h : BasesOk s) (decl : Declaration) (unit : String) (asked : Option Key)
    (after : List Key) (call : FlowCallId) (params : String) : BasesOk (addCall s decl unit asked after call params).1 := by
  unfold addCall
  split
  · exact basesOk_addKeyed h decl unit asked after call params
  · exact basesOk_addTask h decl unit asked after call params

/-- In a graph a flow builds, each key it counts tasks under has its first task under the key itself. -/
theorem Built.basesOk {s : GraphState} (built : Built s) : BasesOk s := by
  induction built with
  | empty => intro base owner n found; simp at found
  | called s decl unit asked after call params _ ih => exact basesOk_addCall ih decl unit asked after call params

/-- Two calls by one key, the same call, make one task. In a graph a flow builds, a call by its key that
the graph takes, and a second one of the same call from any flow call, give the same task, and the second
leaves the graph as the first left it. -/
theorem Built.addKeyed_again {s t : GraphState} {decl : Declaration} {unit : String} {asked : Option Key}
    {after : List Key} {call : FlowCallId} {params : String} {node : GraphNode} (built : Built s)
    (first : addKeyed s decl unit asked after call params = (t, .ok node)) (again : FlowCallId) :
    addKeyed t decl unit asked after again params = (t, .ok node) := by
  unfold addKeyed at first
  dsimp only at first
  split at first
  · rename_i found_node found
    split at first
    · rename_i same
      cases first
      exact addKeyed_found found same again
    · cases first
  · rename_i none_
    obtain ⟨n, laid, counted, nodes, _, is, key, kind, unitEq, calledAfter, paramsEq, keyedEq⟩ := addTask_ok first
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
    have same : node.sameCall decl unit asked after params = true := by
      simp [GraphNode.sameCall, kind, unitEq, calledAfter, paramsEq, keyedEq]
    exact addKeyed_found findNode same again

/-- A task call the graph takes with a task of its own gives a task whose key the graph did not hold. -/
theorem addTask_fresh {s : GraphState} {decl : Declaration} {unit : String} {asked : Option Key}
    {after : List Key} {call : FlowCallId} {params : String} {node : GraphNode}
    (ok : (addTask s decl unit asked after call params).2 = .ok node) : node.key ∉ s.nodes.map (·.key) := by
  unfold addTask at ok
  dsimp only at ok
  split at ok
  · cases ok
  split at ok
  · cases ok
  rename_i fresh
  split at ok
  · cases ok
  split at ok
  · cases ok
  · cases ok
    intro mem
    obtain ⟨old, oldMem, eq⟩ := List.mem_map.mp mem
    apply fresh
    simp only [List.any_eq_true]
    exact ⟨old, oldMem, by simp [eq]⟩

/-- A task call the graph takes gives a task the graph holds, and leaves the graph as it was; or it
creates a task of a key the graph did not hold, which it adds after the others. -/
theorem addCall_ok {s : GraphState} {decl : Declaration} {unit : String} {asked : Option Key}
    {after : List Key} {call : FlowCallId} {params : String} {node : GraphNode}
    (ok : (addCall s decl unit asked after call params).2 = .ok node) :
    ((addCall s decl unit asked after call params).1 = s ∧ node ∈ s.nodes)
      ∨ (node.key ∉ s.nodes.map (·.key) ∧ (addCall s decl unit asked after call params).1.nodes = s.nodes ++ [node]) := by
  have created : (addTask s decl unit asked after call params).2 = .ok node →
      node.key ∉ s.nodes.map (·.key) ∧ (addTask s decl unit asked after call params).1.nodes = s.nodes ++ [node] := by
    intro made
    refine ⟨addTask_fresh made, ?_⟩
    rw [addTask_nodes s decl unit asked after call params, made]
  unfold addCall at ok ⊢
  by_cases k : keyGiven asked = true
  · simp only [k, ↓reduceIte] at ok ⊢
    unfold addKeyed at ok ⊢
    dsimp only at ok ⊢
    cases held : s.nodes.find? (·.key == baseKey decl unit asked) with
    | some found =>
      simp only [held] at ok
      by_cases same : found.sameCall decl unit asked after params = true
      · simp only [same, ↓reduceIte] at ok ⊢
        cases ok
        exact .inl ⟨by trivial, List.mem_of_find?_eq_some held⟩
      · simp only [same] at ok
        cases ok
    | none =>
      simp only [held] at ok
      exact .inr (created ok)
  · simp only [k] at ok ⊢
    exact .inr (created ok)

/-- A task call the graph refuses leaves its tasks as they were. -/
theorem addCall_error {s : GraphState} {decl : Declaration} {unit : String} {asked : Option Key}
    {after : List Key} {call : FlowCallId} {params : String} {why : GraphRefusal}
    (refused : (addCall s decl unit asked after call params).2 = .error why) :
    (addCall s decl unit asked after call params).1.nodes = s.nodes := by
  have byTask : (addTask s decl unit asked after call params).2 = .error why →
      (addTask s decl unit asked after call params).1.nodes = s.nodes := by
    intro r
    rw [addTask_nodes s decl unit asked after call params, r, List.append_nil]
  unfold addCall at refused ⊢
  by_cases k : keyGiven asked = true
  · simp only [k, ↓reduceIte] at refused ⊢
    unfold addKeyed at refused ⊢
    dsimp only at refused ⊢
    cases held : s.nodes.find? (·.key == baseKey decl unit asked) with
    | some found =>
      dsimp only
      split <;> rfl
    | none =>
      simp only [held] at refused
      exact byTask refused
  · simp only [k] at refused ⊢
    exact byTask refused

/-- A task call that gives a task the graph holds leaves the graph as it was: the call finds the task
of its key, and changes nothing. -/
theorem addCall_found {s : GraphState} {decl : Declaration} {unit : String} {asked : Option Key}
    {after : List Key} {call : FlowCallId} {params : String} {node : GraphNode}
    (ok : (addCall s decl unit asked after call params).2 = .ok node) (held : node.key ∈ s.nodes.map (·.key)) :
    (addCall s decl unit asked after call params).1 = s := by
  rcases addCall_ok ok with ⟨same, _⟩ | ⟨fresh, _⟩
  · exact same
  · exact absurd held fresh

/-- A task call keeps every task the graph held. -/
theorem addCall_keeps (s : GraphState) (decl : Declaration) (unit : String) (asked : Option Key)
    (after : List Key) (call : FlowCallId) (params : String) :
    s.nodes <+: (addCall s decl unit asked after call params).1.nodes := by
  cases answer : (addCall s decl unit asked after call params).2 with
  | ok node =>
    rcases addCall_ok answer with ⟨same, _⟩ | ⟨_, nodes⟩
    · rw [same]; exact List.prefix_refl _
    · rw [nodes]; exact List.prefix_append _ _
  | error why => rw [addCall_error answer]; exact List.prefix_refl _

/-- Two tasks of a graph whose keys are distinct are one when their keys are. -/
theorem GraphNode.eq_of_key : ∀ {l : List GraphNode} {a b : GraphNode}, (l.map (·.key)).Nodup → a ∈ l → b ∈ l →
    a.key = b.key → a = b
  | [], _, _, _, ma, _, _ => by simp at ma
  | x :: rest, a, b, nd, ma, mb, eq => by
    rw [List.map_cons, List.nodup_cons] at nd
    rcases List.mem_cons.mp ma with rfl | ma' <;> rcases List.mem_cons.mp mb with rfl | mb'
    · rfl
    · exact absurd (by rw [eq]; exact List.mem_map_of_mem (f := (·.key)) mb') nd.1
    · exact absurd (by rw [← eq]; exact List.mem_map_of_mem (f := (·.key)) ma') nd.1
    · exact GraphNode.eq_of_key nd.2 ma' mb' eq

/-- A call by its key of the same call as the one that created a task the graph holds under that key,
from any flow call, gives that task and leaves the graph as it was. -/
theorem addCall_again {s : GraphState} {decl : Declaration} {unit : String} {key : Key} {after : List Key}
    {params : String} {node : GraphNode} (isKeyed : keyGiven (some key) = true) (held : node ∈ s.nodes)
    (named : node.key = key) (distinct : (s.nodes.map (·.key)).Nodup)
    (same : node.sameCall decl unit (some key) after params = true) (call : FlowCallId) :
    addCall s decl unit (some key) after call params = (s, .ok node) := by
  have base : baseKey decl unit (some key) = key := by
    simp only [keyGiven, Bool.not_eq_true'] at isKeyed
    simp [baseKey, isKeyed]
  have found : s.nodes.find? (·.key == baseKey decl unit (some key)) = some node := by
    rw [base]
    cases first : s.nodes.find? (·.key == key) with
    | none => exact absurd held (fun mem => by simpa [named] using List.find?_eq_none.mp first node mem)
    | some other =>
      have otherMem := List.mem_of_find?_eq_some first
      have otherKey : other.key = key := by simpa using List.find?_some first
      rw [GraphNode.eq_of_key distinct otherMem held (otherKey.trans named.symm)]
  unfold addCall
  simp only [isKeyed, ↓reduceIte]
  exact addKeyed_found found same call

/-- info: 'Contraagent.Built.addKeyed_again' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms Built.addKeyed_again

end Contraagent
