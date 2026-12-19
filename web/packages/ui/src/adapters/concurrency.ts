// The tasks running at once over a run's time, against its limits, and the tasks that
// waited, under the overview's timeline (`ca-waterfall`). Pure.
import type { DeferralCause, Plan } from '@contraagent/api';
import type { Waterfall } from './waterfall.js';

/** Of the tasks that waited at a moment for a limit, how many waited for which. */
export interface Waiting {
  /** Every slot of the run was taken (`max_workers`). */
  slots: number;
  /** A slot was free, but its kind's own limit was taken (`max_concurrent`). */
  kind: number;
}

/** From `start` to `end` (epoch ms), the same counts throughout. */
export interface LoadStep {
  start: number;
  end: number;
  running: number;
  waiting: Waiting;
}

/** The tasks running at once over the axis: the run's (`kind` null), or one kind's that has a limit of its own. */
export interface LoadLane {
  kind: string | null;
  /** The limit: the run's slots, or the kind's own; null when the run recorded none. */
  limit: number | null;
  /** In time order, back to back from the first to the last change. */
  steps: LoadStep[];
  /** The most running at once, and the most running and waiting for a limit together. */
  peak: number;
  peakDemand: number;
}

/** A task the queue deferred, never launched, at a moment of the axis. */
export interface LoadDeferral {
  at: number;
  key: string;
  cause: DeferralCause | null;
  /** The reason the run recorded, for a cause with no words. */
  reason: string;
}

export interface Load {
  lanes: LoadLane[];
  deferrals: LoadDeferral[];
}

/** A wait shorter than this is the error of the times a row holds (its end and its time, to 0.1s), not a wait. */
const NOISE_MS = 300;

/**
 * A step this short is the error of the times the records hold: a try's start is its row's time
 * less its time, to 0.1s, and the next task starts as the row is written. It is drawn, but no peak
 * counts it.
 */
const SLIVER_MS = 250;

const at = (iso: string | null | undefined): number => (iso ? Date.parse(iso) : Number.NaN);

/** The tasks that waited for a limit, whichever. */
export const waitingCount = (w: Waiting): number => w.slots + w.kind;

/**
 * How many tasks ran and waited at each moment of the waterfall's axis: the run's lane against
 * `maxWorkers`, then one lane for each kind with a limit of its own (plan `max_concurrent`). A
 * task waits from the moment it could start (it was queued, and every task it comes after ended)
 * until its first try, between its tries, and, never launched, until it was deferred or, in a live
 * run, until now; a moment of a wait counts when a limit held it: every slot taken, else its
 * kind's limit taken. A moment under both limits does not: a claim, a conflict or a retry's wait
 * held it, or the time between the queue's start of a try and its launch, which a row does not
 * hold. Null for a waterfall with no try.
 */
export function concurrency(wf: Waterfall, plan: Plan, maxWorkers: number | null, live: boolean, now: number): Load | null {
  const tasks = wf.kinds.flatMap((k) => k.tasks);
  if (!tasks.some((t) => t.bars.length)) return null;
  const nodes = new Map(plan.nodes.map((n) => [n.key, n]));
  const ended = new Map<string, number>();
  for (const t of tasks) {
    const last = t.bars[t.bars.length - 1];
    if (last && last.end !== null && t.task.outcome !== 'running' && t.task.outcome !== 'waiting') ended.set(t.task.key, last.end);
  }
  const limits = new Map<string, number>();
  for (const n of plan.nodes) if (typeof n.max_concurrent === 'number') limits.set(n.kind, n.max_concurrent);

  type Span = { start: number; end: number; kind: string; wait: boolean };
  const spans: Span[] = [];
  const deferrals: LoadDeferral[] = [];
  const clip = (s: number, e: number) => [Math.max(s, wf.start), Math.min(e, wf.end)] as const;
  for (const t of tasks) {
    const kind = t.task.kind;
    const runs = t.bars.map((b) => ({ start: b.start, end: b.end ?? now })).filter((b) => b.end > b.start);
    for (const b of runs) spans.push({ ...b, kind, wait: false });
    const node = nodes.get(t.task.key);
    const deferredAt = at(node?.deferred_at);
    if (!Number.isNaN(deferredAt))
      deferrals.push({ at: deferredAt, key: t.task.key, cause: t.task.deferredCause, reason: t.task.deferred });
    // When it could start: queued, and every earlier task ended; never, while one has not.
    const deps = (node?.after ?? []).map((k) => ended.get(k));
    const ready = deps.some((e) => e === undefined) ? Number.NaN : Math.max(at(node?.ts), ...(deps as number[]));
    const waits: [number, number][] = [];
    if (!Number.isNaN(ready)) {
      const first = runs[0]?.start ?? (!Number.isNaN(deferredAt) ? deferredAt : live && t.task.outcome === 'waiting' ? now : Number.NaN);
      if (!Number.isNaN(first)) waits.push([ready, first]);
    }
    for (let i = 1; i < runs.length; i++) waits.push([runs[i - 1]!.end, runs[i]!.start]);
    for (const [s, e] of waits) {
      const [cs, ce] = clip(s, e);
      if (ce - cs >= NOISE_MS) spans.push({ start: cs, end: ce, kind, wait: true });
    }
  }

  // A sweep over every change: the counts of each kind between two changes.
  const edges = [...new Set(spans.flatMap((s) => [s.start, s.end]))].sort((a, b) => a - b);
  const kinds = [...new Set(spans.map((s) => s.kind))];
  const index = new Map(edges.map((e, i) => [e, i]));
  const zeros = (): number[] => Array.from({ length: edges.length }, () => 0);
  const delta = (kind: string) => ({ kind, run: zeros(), wait: zeros() });
  const deltas = new Map(kinds.map((k) => [k, delta(k)]));
  for (const s of spans) {
    const d = deltas.get(s.kind)!;
    const arr = s.wait ? d.wait : d.run;
    arr[index.get(s.start)!]! += 1;
    arr[index.get(s.end)!]! -= 1;
  }
  const lanes: LoadLane[] = [
    { kind: null, limit: maxWorkers || null, steps: [], peak: 0, peakDemand: 0 },
    ...[...limits].filter(([k]) => deltas.has(k)).map(([kind, limit]): LoadLane => ({ kind, limit, steps: [], peak: 0, peakDemand: 0 })),
  ];
  const byKind = new Map(lanes.filter((l) => l.kind !== null).map((l) => [l.kind!, l]));
  const run = new Map(kinds.map((k) => [k, 0]));
  const wait = new Map(kinds.map((k) => [k, 0]));
  for (let i = 0; i < edges.length - 1; i++) {
    for (const k of kinds) {
      const d = deltas.get(k)!;
      run.set(k, run.get(k)! + d.run[i]!);
      wait.set(k, wait.get(k)! + d.wait[i]!);
    }
    const start = edges[i]!;
    const end = edges[i + 1]!;
    const running = [...run.values()].reduce((a, n) => a + n, 0);
    const full = maxWorkers ? running >= maxWorkers : false;
    const all: Waiting = { slots: 0, kind: 0 };
    for (const k of kinds) {
      const w = wait.get(k)!;
      if (!w) continue;
      const limit = limits.get(k);
      const why: keyof Waiting | null = full ? 'slots' : limit !== undefined && run.get(k)! >= limit ? 'kind' : null;
      if (why) all[why] += w;
      const lane = byKind.get(k);
      if (lane) push(lane, { start, end, running: run.get(k)!, waiting: { slots: 0, kind: 0, ...(why ? { [why]: w } : {}) } });
    }
    push(lanes[0]!, { start, end, running, waiting: all });
    for (const [k, lane] of byKind) if (!wait.get(k)) push(lane, { start, end, running: run.get(k)!, waiting: { slots: 0, kind: 0 } });
  }
  deferrals.sort((a, b) => a.at - b.at);
  return { lanes, deferrals };
}

/** Adds a step to a lane, joined to the last when the counts are the same. */
function push(lane: LoadLane, step: LoadStep): void {
  const last = lane.steps[lane.steps.length - 1];
  const same =
    last &&
    last.end === step.start &&
    last.running === step.running &&
    last.waiting.slots === step.waiting.slots &&
    last.waiting.kind === step.waiting.kind;
  if (same) last.end = step.end;
  else lane.steps.push(step);
  const s = same ? last : step;
  if (s.end - s.start < SLIVER_MS) return;
  lane.peak = Math.max(lane.peak, s.running);
  lane.peakDemand = Math.max(lane.peakDemand, s.running + waitingCount(s.waiting));
}

/** The step a moment falls in; null outside every step. */
export function stepAt(lane: LoadLane, t: number): LoadStep | null {
  let lo = 0;
  let hi = lane.steps.length - 1;
  while (lo <= hi) {
    const mid = (lo + hi) >> 1;
    const s = lane.steps[mid]!;
    if (t < s.start) hi = mid - 1;
    else if (t >= s.end) lo = mid + 1;
    else return s;
  }
  return null;
}
