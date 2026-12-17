import { deriveRun, type JournalRow, type Plan, type Procs } from '@contraagent/api';
import { describe, expect, it } from 'vitest';
import { concurrency, stepAt } from './concurrency.js';
import { waterfall } from './waterfall.js';

const T0 = Date.parse('2026-10-14T00:00:00Z');
const iso = (s: number) => new Date(T0 + s * 1000).toISOString();

const row = (key: string, kind: string, end: number, wall: number, extra: Partial<JournalRow> = {}): JournalRow => ({
  ts: iso(end),
  key,
  kind,
  unit: key,
  stop: 'completed',
  ok: true,
  reason: '',
  wall_s: wall,
  hops: [],
  ...extra,
});

const node = (key: string, kind: string, state: string, extra: Record<string, unknown> = {}) => ({
  key,
  kind,
  unit: key,
  state,
  after: [],
  ts: iso(0),
  ...extra,
});

function load(
  journal: JournalRow[],
  nodes: object[],
  maxWorkers: number | null,
  procs: Procs | null = null,
  live = false,
  now = T0 + 60e3,
) {
  const plan = { nodes, groups: [] } as unknown as Plan;
  const wf = waterfall(deriveRun(journal, plan).rows, plan, procs, live, now, (_k, age) => now - age * 1000)!;
  return concurrency(wf, plan, maxWorkers, live, now)!;
}

/** A lane's steps as [start s, end s, running, waiting for the run's limit, waiting for the kind's]. */
const steps = (lane: { steps: { start: number; end: number; running: number; waiting: { slots: number; kind: number } }[] }) =>
  lane.steps.map((s) => [(s.start - T0) / 1000, (s.end - T0) / 1000, s.running, s.waiting.slots, s.waiting.kind]);

describe('concurrency', () => {
  it('counts the tasks running at each moment, and a task queued while every slot is taken as waiting for the run limit', () => {
    // Two slots: a and b run from 0, c is queued at 0 and starts when a ends at 4.
    const l = load(
      [row('a', 'k', 4, 4), row('b', 'k', 6, 6), row('c', 'k', 9, 5)],
      [node('a', 'k', 'done'), node('b', 'k', 'done'), node('c', 'k', 'done')],
      2,
    );
    expect(l.lanes).toHaveLength(1);
    const [run] = l.lanes;
    expect(run).toMatchObject({ kind: null, limit: 2, peak: 2, peakDemand: 3 });
    expect(steps(run!)).toEqual([
      [0, 4, 2, 1, 0],
      [4, 6, 2, 0, 0],
      [6, 9, 1, 0, 0],
    ]);
    expect(stepAt(run!, T0 + 5000)?.running).toBe(2);
    expect(stepAt(run!, T0 + 9500)).toBeNull();
  });

  it('gives a kind with a limit of its own a lane, and counts a wait under the run limit at the kind limit for it', () => {
    // Three slots; review may run one at a time: r2 waits for r1 while a slot is free.
    const l = load(
      [row('r1', 'review', 3, 3), row('r2', 'review', 5, 2), row('w', 'write', 5, 5)],
      [
        node('r1', 'review', 'done', { max_concurrent: 1 }),
        node('r2', 'review', 'done', { max_concurrent: 1 }),
        node('w', 'write', 'done'),
      ],
      3,
    );
    expect(l.lanes.map((x) => [x.kind, x.limit])).toEqual([
      [null, 3],
      ['review', 1],
    ]);
    expect(steps(l.lanes[0]!)).toEqual([
      [0, 3, 2, 0, 1],
      [3, 5, 2, 0, 0],
    ]);
    expect(steps(l.lanes[1]!)).toEqual([
      [0, 3, 1, 0, 1],
      [3, 5, 1, 0, 0],
    ]);
  });

  it('counts no wait under both limits, nor one shorter than the times a row holds', () => {
    // b is queued after a ends (it waits for a), and starts 2s later with every slot free: a claim held it, not a limit.
    const l = load(
      [row('a', 'k', 2, 2), row('b', 'k', 6, 2), row('c', 'k', 2.2, 2)],
      [node('a', 'k', 'done'), node('b', 'k', 'done', { after: ['a'] }), node('c', 'k', 'done', { ts: iso(0.1) })],
      4,
    );
    expect(l.lanes[0]!.peakDemand).toBe(2);
    expect(l.lanes[0]!.steps.every((s) => s.waiting.slots === 0 && s.waiting.kind === 0)).toBe(true);
  });

  it('counts a task deferred after it waited, until it was deferred, and lists the deferral at its time', () => {
    const l = load(
      [row('a', 'k', 5, 5)],
      [
        node('a', 'k', 'done'),
        node('b', 'k', 'pending', { deferred: 'run cost limit', deferred_cause: { cause: 'run_spend' }, deferred_at: iso(5) }),
      ],
      1,
    );
    expect(steps(l.lanes[0]!)).toEqual([[0, 5, 1, 1, 0]]);
    expect(l.deferrals).toEqual([{ at: T0 + 5000, key: 'b', cause: { cause: 'run_spend' }, reason: 'run cost limit' }]);
  });

  it('runs a live task from its attempt start until now, and counts a task that waits until now', () => {
    const now = T0 + 10e3;
    const procs = {
      alive: true,
      launches: [{ key: 'a', age_s: 3, started_at: iso(2) }],
      python_tasks: [],
      max_workers: 1,
    } as unknown as Procs;
    const l = load([], [node('a', 'k', 'running'), node('b', 'k', 'pending')], 1, procs, true, now);
    expect(steps(l.lanes[0]!)).toEqual([[2, 10, 1, 1, 0]]);
  });

  it('leaves a step of a few milliseconds out of the peak: two records of one moment', () => {
    // b's row says it started 50 ms before a's row ended: the order the two were written.
    const l = load([row('a', 'k', 2, 2), row('b', 'k', 4, 2.05)], [node('a', 'k', 'done'), node('b', 'k', 'done', { ts: iso(2) })], 1);
    expect(l.lanes[0]!.steps.some((s) => s.running === 2)).toBe(true);
    expect(l.lanes[0]!.peak).toBe(1);
  });
});
