import Contraagent.Pipeline.Graph

/-!
# A task call adds the task the graph holds for it

Of the description of `Graph.add`: a task call the graph takes adds the task it holds for
the call to the end of its tasks, and one it refuses adds none (`addTask_nodes`). The other
records of the graph change, but no task is taken away or changed.
-/

namespace Contraagent

theorem insertNode_nodes (s : GraphState) (node : GraphNode) (base : String) (n : Nat) :
    (insertNode s node base n).nodes = s.nodes ++ [node] := by
  unfold insertNode
  dsimp only
  repeat' split
  all_goals rfl

theorem takeLayout_nodes {s laid : GraphState} {decl : Declaration} (taken : takeLayout s decl = .ok laid) :
    laid.nodes = s.nodes := by
  unfold takeLayout at taken
  repeat' split at taken
  all_goals first | (cases taken; rfl) | cases taken

/-- A task call the graph takes adds its task to those the graph holds; one it refuses adds
none. -/
theorem addTask_nodes (s : GraphState) (decl : Declaration) (unit : String) (asked : Option Key)
    (after : List Key) (call : FlowCallId) (params : String := "") :
    (addTask s decl unit asked after call params).1.nodes
      = s.nodes ++ match (addTask s decl unit asked after call params).2 with
        | .ok node => [node]
        | .error _ => [] := by
  unfold addTask
  dsimp only
  split
  · simp
  · split
    · simp
    · split
      · simp
      · rename_i laid taken
        split
        · simp [takeLayout_nodes taken]
        · simp [insertNode_nodes, takeLayout_nodes taken]

/-- info: 'Contraagent.addTask_nodes' depends on axioms: [propext, Classical.choice, Quot.sound] -/
#guard_msgs in
#print axioms addTask_nodes

end Contraagent
