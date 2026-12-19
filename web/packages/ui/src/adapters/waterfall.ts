// The overview's waterfall (`ca-waterfall`): every task of the run in the
// pipeline's order under its kind, each try a bar on one time axis, and what a
// task's tries add up to. Pure.
import { isFinished, isPython, type JournalRow, type Plan, type Procs, type TaskRow } from '@contraagent/api';
import { correctionCount } from './filters.js';

/** How a bar is drawn: a try that ended done, failed or partly done, or one that runs. */
export type WaterfallTone = 'done' | 'failed' | 'partial' | 'running';

/** One try of a task on the axis, epoch ms. */
export interface WaterfallBar {
  start: number;
  /** Null: it runs, the bar grows to now. */
  end: number | null;
  tone: WaterfallTone;
  /** Of a model switch: the share of the try's time on the hops before the last, 0 to 1; 0 for one hop. */
  before: number;
  /** Its journal row; null while it runs. */
  row: JournalRow | null;
}

export interface WaterfallTask {
  task: TaskRow;
  bars: WaterfallBar[];
  /** A waiting task of a live run whose earlier tasks are all finished: since when (epoch ms); else null. */
  readySince: number | null;
  /** Seconds of its tries, the running one so far included. */
  wall: number;
  cost: number;
  /** Its agent sessions that reported no cost. */
  costUnknown: number;
  /** Its tries that ran and failed, oldest first. */
  failures: JournalRow[];
  /** Its tries that switched models (more than one hop). */
  switches: JournalRow[];
  /** Failed checks sent back to its agent sessions, over its tries. */
  corrections: number;
  /** Nothing to report beside its bars: done on its first try, one hop, no correction. */
  quiet: boolean;
}

export interface WaterfallKind {
  kind: string;
  python: boolean;
  tasks: WaterfallTask[];
  /** Its tasks with nothing left to do (`isFinished`). */
  finished: number;
  /** From its first try's start to its last try's end (now, while one runs); null before any try. */
  span: { start: number; end: number | null } | null;
  wall: number;
  cost: number;
  costUnknown: number;
}

export interface Waterfall {
  kinds: WaterfallKind[];
  /** The axis, epoch ms: from the first try (or the first task queued) to the last end, or to now while the run lives. */
  start: number;
  end: number;
}

/** The epoch ms of an ISO time; NaN for none. */
const at = (iso: string | null | undefined): number => (iso ? Date.parse(iso) : Number.NaN);

/** A finished try as a bar: it ended at its row's time, after its time. */
function barOf(r: JournalRow): WaterfallBar {
  const end = at(r.ts);
  const hops = r.hops ?? [];
  const total = hops.reduce((s, h) => s + (h.wall_s || 0), 0);
  const before = hops.length > 1 && total > 0 ? hops.slice(0, -1).reduce((s, h) => s + (h.wall_s || 0), 0) / total : 0;
  const tone: WaterfallTone = r.stop === 'partial' ? 'partial' : r.ok ? 'done' : 'failed';
  return { start: end - (r.wall_s || 0) * 1000, end, tone, before, row: r };
}

/**
 * The run as a waterfall: its tasks (`rows`, in plan order) under their kinds, the kinds in the order
 * the plan first names them; each try a bar, the running ones (from `procs`, their start the
 * attempt's `started_at`, else `startOf(key, ageS)`) growing until `now`. Null for a run with no task.
 */
export function waterfall(
  rows: readonly TaskRow[],
  plan: Plan,
  procs: Procs | null,
  live: boolean,
  now: number,
  startOf: (key: string, ageS: number) => number,
): Waterfall | null {
  if (!rows.length) return null;
  // When each running task's attempt started: its marker's time, else its age in whole seconds.
  const running = new Map<string, { age: number; at: number }>();
  for (const l of [...(procs?.launches ?? []), ...(procs?.python_tasks ?? [])]) running.set(l.key, { age: l.age_s, at: at(l.started_at) });
  const nodes = new Map(plan.nodes.map((n) => [n.key, n]));
  const ended = new Map<string, number>();
  for (const t of rows) {
    const last = t.attempts[t.attempts.length - 1];
    if (last && isFinished(t.outcome)) ended.set(t.key, at(last.ts));
  }
  const kinds = new Map<string, WaterfallKind>();
  for (const t of rows) {
    const bars = t.tries.map(barOf);
    const proc = running.get(t.key);
    let wall = t.wall_s;
    if (t.outcome === 'running' && proc !== undefined) {
      // Its try runs from its attempt's start, after its tries that ended. An attempt that started before
      // the last of them ended is that one: its row came in before the plan and the processes said so.
      // With no start of its own (a run of an earlier release), its age says it, from the last end at the earliest.
      const ended = Math.max(-Infinity, ...bars.map((b) => b.end ?? -Infinity));
      const start = Number.isNaN(proc.at) ? Math.max(startOf(t.key, proc.age), ended) : Math.min(proc.at, now);
      if (Number.isNaN(proc.at) || start > ended) {
        bars.push({ start, end: null, tone: 'running', before: 0, row: null });
        wall += (now - start) / 1000;
      }
    }
    const node = nodes.get(t.key);
    // A task waiting with every earlier task finished, in a live run: it could start since the last of them ended.
    const readySince =
      live && t.outcome === 'waiting' && !t.waits_for.length
        ? Math.max(at(node?.ts) || 0, ...(node?.after ?? []).map((k) => ended.get(k) ?? 0)) || null
        : null;
    const failures = t.tries.filter((r) => !r.ok && r.stop !== 'partial');
    const switches = t.tries.filter((r) => (r.hops ?? []).length > 1);
    const corrections = t.tries.reduce((s, r) => s + correctionCount(r), 0);
    const task: WaterfallTask = {
      task: t,
      bars,
      readySince,
      wall,
      cost: t.tries.reduce((s, r) => s + (r.cost_usd ?? 0), 0),
      costUnknown: t.tries.reduce((s, r) => s + (r.cost_unknown ?? 0), 0),
      failures,
      switches,
      corrections,
      quiet: (t.outcome === 'done' || t.outcome === 'skipped') && !failures.length && !switches.length && !corrections,
    };
    let k = kinds.get(t.kind);
    if (!k) {
      k = { kind: t.kind, python: isPython(t), tasks: [], finished: 0, span: null, wall: 0, cost: 0, costUnknown: 0 };
      kinds.set(t.kind, k);
    }
    k.tasks.push(task);
    if (isFinished(t.outcome)) k.finished++;
    k.wall += task.wall;
    k.cost += task.cost;
    k.costUnknown += task.costUnknown;
    for (const b of bars) {
      const s = k.span ?? { start: b.start, end: b.end };
      k.span = {
        start: Math.min(s.start, b.start),
        end: s.end === null || b.end === null ? null : Math.max(s.end, b.end),
      };
    }
  }
  const all = [...kinds.values()];
  const bars = all.flatMap((k) => k.tasks.flatMap((t) => t.bars));
  const queued = plan.nodes.map((n) => at(n.ts)).filter((t) => !Number.isNaN(t));
  const first = Math.min(...bars.map((b) => b.start), ...(bars.length ? [] : queued));
  const start = Number.isFinite(first) ? Math.min(first, now) : now;
  const end = live ? now : Math.max(...bars.map((b) => b.end ?? now), start);
  return { kinds: all, start, end: Math.max(end, start + 1000) };
}
