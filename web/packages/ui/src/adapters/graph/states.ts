// A task's states by severity: the one a mark of several tasks shows.
import type { PlanNode, TaskState } from '@contraagent/api';
import type { NodeCounts } from './types.js';

export const SEVERITY: Record<TaskState, number> = {
  failed: 8,
  running: 7,
  asked: 6,
  blocked: 5,
  partial: 4,
  pending: 3,
  cancelled: 2,
  skipped: 1,
  done: 0,
};

/** The state a mark of several tasks shows: the most severe of them. */
export const worstState = (nodes: readonly PlanNode[]): TaskState =>
  nodes.reduce<TaskState>((a, n) => (SEVERITY[n.state] > SEVERITY[a] ? n.state : a), 'done');

export const worstOf = (states: readonly TaskState[]): TaskState =>
  states.reduce<TaskState>((a, s) => (SEVERITY[s] > SEVERITY[a] ? s : a), 'done');

/** No tasks, by state: every count 0. */
export const noCounts = (): NodeCounts => ({
  total: 0,
  done: 0,
  partial: 0,
  failed: 0,
  running: 0,
  asked: 0,
  pending: 0,
  skipped: 0,
  blocked: 0,
  cancelled: 0,
});
