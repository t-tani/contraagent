// What happened to each task, in the terms a reader asks about: did it finish,
// fail, never start, or fail and then recover; and for a problem, which task
// caused it. Folded from the journal (finished attempts) and the plan (every
// queued task and what it waits for). Pure.
import type { CancelCause, DeferralCause, FlowCallNode, JournalRow, Plan, PlanNode, TaskState } from './types.js';

/**
 * - `done`: its last attempt completed, first time.
 * - `recovered`: a try that ran failed at least once, then its last attempt completed.
 * - `partial`: its last attempt was partial (stop `partial`): ok, its output a placeholder; not done, not failed.
 * - `failed`: it ran and its last attempt failed.
 * - `not_started`: it never ran: an input was missing or off-contract, or it waits behind a task that failed.
 * - `running`, `waiting` (queued, not started yet), `skipped`.
 * - `asked`: queued, waiting for the answer to a question it asked (plan state `asked`); its attempt goes on once the answer came.
 * - `cancelled`: the run cancelled it (plan state `cancelled`: flow code cancelled it, or no flow call waited for it any
 *   longer), whatever its last attempt ended with, or its last attempt was cancelled (stop `cancelled`); not failed.
 */
export type Outcome =
  | 'done'
  | 'recovered'
  | 'partial'
  | 'failed'
  | 'not_started'
  | 'running'
  | 'asked'
  | 'waiting'
  | 'skipped'
  | 'cancelled';

export interface TaskOutcome {
  key: string;
  kind: string;
  unit: string;
  executor: 'agent' | 'python';
  outcome: Outcome;
  /** Its journal rows, oldest first (a refusal included). */
  attempts: JournalRow[];
  /** The rows of tries that actually ran (`isLaunched`), oldest first. */
  tries: JournalRow[];
  /** For a task that did not start: the failed task upstream that stopped it, if one is known. */
  cause: string | null;
  /** For a task the queue deferred (never launched): why, as the run recorded it; '' when it was not. */
  deferred: string;
  /** The same as data, for words of a reader's language; null when it was not deferred, or the run recorded no cause. */
  deferredCause: DeferralCause | null;
  /** For a task deferred by a time box of flow code (`cause.time_box`): the function (`module.qualname`) of the flow call that entered the box; '' otherwise. */
  deferredIn: string;
  /** For a task deferred by a time box of flow code: the box's number among the boxes its flow call entered, from 1, when that flow call entered more than one; 0 otherwise. */
  deferredBox: number;
  /** For a task the run cancelled: why, as the run recorded it (`PlanNode.cancelled`); '' when it was not. */
  cancelled: string;
  /** The cause of that cancel (`PlanNode.cancelled_cause`); null when it was not cancelled. */
  cancelledCause: CancelCause | null;
}

/** The flow call id and the number of a time box by its name (`<flow call>#<number>`, `cause.time_box`); null for none or another shape. */
export function boxOf(name: string | null | undefined): { call: string; number: number } | null {
  const at = name ? name.lastIndexOf('#') : -1;
  const number = at > 0 ? Number(name!.slice(at + 1)) : Number.NaN;
  return Number.isInteger(number) && number >= 0 ? { call: name!.slice(0, at), number } : null;
}

/** The function of the flow call whose time box deferred a task (`cause.time_box`); '' for the run's deadline or another cause. */
export function deferredIn(plan: Pick<Plan, 'flow_calls'> | null | undefined, cause: DeferralCause | null | undefined): string {
  const box = boxOf(cause?.time_box);
  return box ? (plan?.flow_calls?.find((c) => c.id === box.call)?.function ?? '') : '';
}

/** The number, from 1, of the time box that deferred a task among the boxes its flow call entered, when that flow call entered more than one; 0 otherwise. */
export function deferredBox(plan: Pick<Plan, 'flow_calls'> | null | undefined, cause: DeferralCause | null | undefined): number {
  const box = boxOf(cause?.time_box);
  const boxes = box ? (plan?.flow_calls?.find((c) => c.id === box.call)?.time_boxes ?? []) : [];
  return box && boxes.length > 1 ? box.number + 1 : 0;
}

const isOk = (r: JournalRow) => r.ok;

/**
 * The row is a real try: the task ran. A task refused before launch
 * (`invalid_input`) or skipped also gets a journal row, but never ran: it is
 * not a try, not an agent session, and not a failed attempt.
 */
export const isLaunched = (r: JournalRow): boolean => r.stop !== 'invalid_input' && r.stop !== 'skipped';

/**
 * A task's outcome from its plan node (if any) and its journal rows, oldest
 * first. `recovered` needs a try that ran and failed: a refusal before launch
 * (`invalid_input`) is not a failed attempt, so "not started, then done" is `done`.
 */
export function outcomeOf(node: Pick<PlanNode, 'state'> | undefined, attempts: readonly JournalRow[]): Outcome {
  if (node?.state === 'running' || node?.state === 'asked' || node?.state === 'cancelled') return node.state;
  const last = attempts[attempts.length - 1];
  if (!last) return node?.state === 'blocked' ? 'not_started' : 'waiting';
  if (last.stop === 'skipped') return 'skipped';
  if (last.stop === 'invalid_input') return 'not_started';
  if (last.stop === 'partial') return 'partial';
  if (last.stop === 'cancelled') return 'cancelled';
  if (isOk(last)) return attempts.some((a) => isLaunched(a) && !isOk(a)) ? 'recovered' : 'done';
  return 'failed';
}

/**
 * The retries in `journal`, oldest first: the tries that ran (`isLaunched`)
 * after an earlier try of the same task ran and failed, as in `recovered`. A
 * try after a refusal (`invalid_input`) is not a retry.
 */
export function retries(journal: readonly JournalRow[]): JournalRow[] {
  const failed = new Set<string>();
  const out: JournalRow[] = [];
  for (const r of journal) {
    if (!isLaunched(r)) continue;
    if (failed.has(r.key)) out.push(r);
    if (!isOk(r)) failed.add(r.key);
  }
  return out;
}

/**
 * A plan node's state as an outcome: `blocked` is `not_started` and `pending`
 * is `waiting`. Plan state `done` covers both `done` and `recovered`.
 */
export function planOutcome(state: TaskState): Outcome {
  switch (state) {
    case 'blocked':
      return 'not_started';
    case 'pending':
      return 'waiting';
    default:
      return state;
  }
}

/** Nothing is left to do for the task in this run: done, done after retrying, partial (its later tasks run on its output), skipped, or cancelled. */
export const isFinished = (o: Outcome): boolean =>
  o === 'done' || o === 'recovered' || o === 'partial' || o === 'skipped' || o === 'cancelled';

/** Every task of the run (from the plan, and from the journal for tasks the plan does not list), by key. */
export function taskOutcomes(journal: readonly JournalRow[], plan: Plan): Map<string, TaskOutcome> {
  const rows = new Map<string, JournalRow[]>();
  for (const r of journal) {
    const list = rows.get(r.key);
    if (list) list.push(r);
    else rows.set(r.key, [r]);
  }
  const nodes = new Map(plan.nodes.map((n) => [n.key, n]));
  const keys = [...new Set([...plan.nodes.map((n) => n.key), ...rows.keys()])];
  const callOf = new Map<string, FlowCallNode>();
  // The first flow call of an id, as `find` in `deferredIn` takes it.
  for (const c of plan.flow_calls ?? []) if (!callOf.has(c.id)) callOf.set(c.id, c);
  const deferredBy = (cause: DeferralCause | null | undefined): string => {
    const box = boxOf(cause?.time_box);
    return box ? (callOf.get(box.call)?.function ?? '') : '';
  };
  const boxNumber = (cause: DeferralCause | null | undefined): number => {
    const box = boxOf(cause?.time_box);
    return box && (callOf.get(box.call)?.time_boxes ?? []).length > 1 ? box.number + 1 : 0;
  };
  const out = new Map<string, TaskOutcome>();
  for (const key of keys) {
    const node = nodes.get(key);
    const attempts = rows.get(key) ?? [];
    const first = attempts[0];
    out.set(key, {
      key,
      kind: node?.kind ?? first?.kind ?? '',
      unit: node?.unit ?? first?.unit ?? '',
      executor: node?.executor ?? first?.executor ?? 'agent',
      outcome: outcomeOf(node, attempts),
      attempts,
      tries: attempts.filter(isLaunched),
      cause: null,
      deferred: node?.deferred ?? '',
      deferredCause: node?.deferred_cause ?? null,
      deferredIn: deferredBy(node?.deferred_cause),
      deferredBox: boxNumber(node?.deferred_cause),
      cancelled: node?.cancelled ?? '',
      cancelledCause: node?.cancelled_cause ?? null,
    });
  }
  // A task that did not start: follow what it waits for to the task that actually failed.
  for (const [key, cause] of notStartedCauses(nodes, out)) (out.get(key) as TaskOutcome).cause = cause;
  return out;
}

/**
 * Each task that did not start, and the failed task upstream that stopped it: the first
 * failed task a depth-first walk of what it waits for meets (`after`, in order), going
 * on only through tasks that did not start either; null when there is none. Each task's
 * answer is computed once and shared by the tasks that wait for it, so a long chain of
 * tasks that did not start costs its length, not its length squared.
 */
function notStartedCauses(
  nodes: ReadonlyMap<string, Pick<PlanNode, 'after'>>,
  out: ReadonlyMap<string, Pick<TaskOutcome, 'outcome'>>,
): Map<string, string | null> {
  const memo = new Map<string, string | null>();
  /** Being walked: an edge back to one closes a cycle, which the plan should not have. */
  const open = new Set<string>();
  let cycle = false;
  const rootOf = (key: string): string | null => {
    const had = memo.get(key);
    if (had !== undefined) return had;
    open.add(key);
    let found: string | null = null;
    for (const dep of nodes.get(key)?.after ?? []) {
      const d = out.get(dep);
      if (d?.outcome === 'failed') {
        found = dep;
        break;
      }
      if (d?.outcome === 'not_started') {
        if (open.has(dep)) {
          cycle = true;
          continue;
        }
        const r = rootOf(dep);
        if (r) {
          found = r;
          break;
        }
      }
    }
    open.delete(key);
    memo.set(key, found);
    return found;
  };
  const causes = new Map<string, string | null>();
  for (const [key, t] of out) if (t.outcome === 'not_started') causes.set(key, rootOf(key));
  if (!cycle) return causes;
  // With a cycle the walk's answer depends on where it starts: walk from each task alone.
  for (const key of causes.keys()) causes.set(key, walkCause(nodes, out, key));
  return causes;
}

/** One task's cause by a walk of its own (`notStartedCauses`), each task visited once. */
function walkCause(
  nodes: ReadonlyMap<string, Pick<PlanNode, 'after'>>,
  out: ReadonlyMap<string, Pick<TaskOutcome, 'outcome'>>,
  key: string,
): string | null {
  const seen = new Set<string>();
  const rootOf = (k: string): string | null => {
    for (const dep of nodes.get(k)?.after ?? []) {
      if (seen.has(dep)) continue;
      seen.add(dep);
      const d = out.get(dep);
      if (d?.outcome === 'failed') return dep;
      if (d?.outcome === 'not_started') {
        const r = rootOf(dep);
        if (r) return r;
      }
    }
    return null;
  };
  return rootOf(key);
}

export interface Problem {
  /** The task that failed. */
  task: TaskOutcome;
  /** The tasks that did not start because of it. */
  stopped: TaskOutcome[];
}

export interface Problems {
  /** Failed tasks, the latest first, each with the tasks it stopped. */
  failed: Problem[];
  /** Tasks that did not start for a reason of their own. */
  notStarted: TaskOutcome[];
  /** Partial tasks: ok, their output a placeholder. */
  partial: TaskOutcome[];
  /** Tasks done after retrying. */
  recovered: TaskOutcome[];
}

/**
 * What is wrong with the run, causes first: each failed task with the tasks
 * it stopped, then tasks that did not start for a reason of their own (an
 * input that was never produced by a task). Tasks that recovered are not
 * problems: they are listed apart, after them.
 */
export function problems(outcomes: ReadonlyMap<string, TaskOutcome>): Problems {
  const failed = new Map<string, Problem>();
  for (const t of outcomes.values()) if (t.outcome === 'failed') failed.set(t.key, { task: t, stopped: [] });
  const notStarted: TaskOutcome[] = [];
  for (const t of outcomes.values()) {
    if (t.outcome !== 'not_started') continue;
    const p = t.cause ? failed.get(t.cause) : undefined;
    if (p) p.stopped.push(t);
    else notStarted.push(t);
  }
  const lastTs = (t: TaskOutcome) => t.attempts[t.attempts.length - 1]?.ts ?? '';
  return {
    failed: [...failed.values()].sort((a, b) => lastTs(b.task).localeCompare(lastTs(a.task))),
    notStarted,
    partial: [...outcomes.values()].filter((t) => t.outcome === 'partial'),
    recovered: [...outcomes.values()].filter((t) => t.outcome === 'recovered'),
  };
}

/** How many tasks the run has, and how they ended. */
export function outcomeCounts(outcomes: ReadonlyMap<string, TaskOutcome>): Record<Outcome, number> & { total: number } {
  const c = {
    done: 0,
    recovered: 0,
    partial: 0,
    failed: 0,
    not_started: 0,
    running: 0,
    asked: 0,
    waiting: 0,
    skipped: 0,
    cancelled: 0,
    total: 0,
  };
  for (const t of outcomes.values()) {
    c[t.outcome]++;
    c.total++;
  }
  return c;
}

/**
 * One task of the run as a list shows it: what happened to it (`TaskOutcome`)
 * and what its tries add up to. A task that never ran has no tries: `wall_s` 0,
 * `last_ts` and `last_stop` ''.
 */
export interface TaskRow extends TaskOutcome {
  /** Its loop pass (the innermost loop of its flow path), from 1; null outside a loop. */
  pass: number | null;
  /** Time of its tries, summed, in seconds. */
  wall_s: number;
  /** When its last journal row was written; '' for none. */
  last_ts: string;
  /** The stop of its last journal row; '' for none. */
  last_stop: string;
  /** A waiting task: the keys of the earlier tasks it waits for that have not finished, in plan order. */
  waits_for: string[];
  /** The names it holds while it runs (`claims`); empty for none. */
  claims: string[];
  /** Its task call's `priority`: a tie-breaker in the queue's order; 0 by default. */
  priority: number;
}

/** The innermost loop pass of a plan node's flow path; null outside a loop (a pass not counted reads as the first). */
export function loopPass(node: Pick<PlanNode, 'flow'> | undefined): number | null {
  const frames = Array.isArray(node?.flow) ? node.flow : [];
  for (let i = frames.length - 1; i >= 0; i--) {
    const loops = frames[i]?.loops ?? [];
    const inner = loops[loops.length - 1];
    if (inner) return typeof inner.pass === 'number' && inner.pass >= 1 ? inner.pass : 1;
  }
  return null;
}

/**
 * Every task of the run, one row each, from its outcomes (`taskOutcomes`): the
 * plan joined with the journal, so a task that never ran (waiting, not started)
 * is a row too. In plan order. Views read them from `deriveRun(...).rows`.
 */
export function taskRows(outcomes: ReadonlyMap<string, TaskOutcome>, plan: Plan): TaskRow[] {
  const nodes = new Map(plan.nodes.map((n) => [n.key, n]));
  return [...outcomes.values()].map((t) => {
    const last = t.attempts[t.attempts.length - 1];
    const node = nodes.get(t.key);
    return {
      ...t,
      pass: loopPass(node),
      wall_s: t.tries.reduce((s, r) => s + (r.wall_s || 0), 0),
      last_ts: last?.ts ?? '',
      last_stop: last?.stop ?? '',
      waits_for: t.outcome === 'waiting' ? (node?.after ?? []).filter((d) => !isFinished(outcomes.get(d)?.outcome ?? 'waiting')) : [],
      claims: node?.claims ?? [],
      priority: node?.priority ?? 0,
    };
  });
}

/** The task to open by default: a running agent task, else the agent task that ran last (it has a transcript); never a Python task. Its key, or null. */
export function latestTask(rows: readonly TaskRow[]): string | null {
  const agent = rows.filter((t) => t.executor !== 'python');
  const running = agent.find((t) => t.outcome === 'running');
  if (running) return running.key;
  const ran = (t: TaskRow) => t.tries[t.tries.length - 1]?.ts ?? '';
  const last = agent.filter(ran).sort((a, b) => ran(b).localeCompare(ran(a)))[0];
  return last?.key ?? null;
}
