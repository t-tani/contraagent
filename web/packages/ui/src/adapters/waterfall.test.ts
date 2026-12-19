import { deriveRun, type JournalRow, type Plan, type Procs } from '@contraagent/api';
import { describe, expect, it } from 'vitest';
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
  cost_usd: 0.01,
  hops: [],
  ...extra,
});

const node = (key: string, kind: string, state: string, after: string[] = [], ts = 0) => ({
  key,
  kind,
  unit: key,
  state,
  after,
  ts: iso(ts),
});

function run(journal: JournalRow[], plan: Plan, procs: Procs | null = null, live = false, now = T0 + 60e3) {
  return waterfall(deriveRun(journal, plan).rows, plan, procs, live, now, (_k, age) => now - age * 1000)!;
}

describe('waterfall', () => {
  it('groups the tasks under their kinds in the order the plan first names them, each try a bar that ends at its row', () => {
    const plan = { nodes: [node('a', 'prep', 'done'), node('b', 'sum', 'done'), node('c', 'prep', 'done')], groups: [] } as unknown as Plan;
    const wf = run([row('a', 'prep', 2, 2), row('b', 'sum', 9, 5), row('c', 'prep', 3, 1)], plan);
    expect(wf.kinds.map((k) => [k.kind, k.tasks.map((t) => t.task.key)])).toEqual([
      ['prep', ['a', 'c']],
      ['sum', ['b']],
    ]);
    expect(wf.kinds[0]!.tasks[0]!.bars[0]).toMatchObject({ start: T0, end: T0 + 2000, tone: 'done' });
    expect(wf.kinds[0]!.span).toEqual({ start: T0, end: T0 + 3000 });
    expect([wf.start, wf.end]).toEqual([T0, T0 + 9000]);
    expect(wf.kinds.flatMap((k) => k.tasks.map((t) => t.quiet))).toEqual([true, true, true]);
  });

  it('marks what is worth a note: the failed tries before a task was done, a model switch and its share of the try, corrections', () => {
    const plan = { nodes: [node('a', 'k', 'done'), node('b', 'k', 'done'), node('c', 'k', 'done')], groups: [] } as unknown as Plan;
    const hops = [
      { model: 'm1', stop: 'rate_limited', wall_s: 1 },
      { model: 'm2', stop: 'completed', wall_s: 3 },
    ];
    const wf = run(
      [
        row('a', 'k', 2, 2, { ok: false, stop: 'error', reason: 'tool crashed' }),
        row('a', 'k', 5, 2, { attempt: 1 }),
        row('b', 'k', 4, 4, { hops }),
        row('c', 'k', 6, 3, { rounds: 2 }),
      ],
      plan,
    );
    const [a, b, c] = wf.kinds[0]!.tasks;
    expect(a!.bars.map((x) => x.tone)).toEqual(['failed', 'done']);
    expect(a!.failures.map((r) => r.reason)).toEqual(['tool crashed']);
    expect(b!.switches).toHaveLength(1);
    expect(b!.bars[0]!.before).toBe(0.25);
    expect(c!.corrections).toBe(1);
    expect([a!.quiet, b!.quiet, c!.quiet]).toEqual([false, false, false]);
    expect(wf.kinds[0]!.wall).toBe(11);
  });

  it('while live: a running try grows from its start until now, and a task whose earlier tasks are done waits from when the last ended', () => {
    const now = T0 + 20e3;
    const plan = {
      nodes: [
        node('a', 'k', 'done'),
        node('b', 'k', 'running', ['a']),
        node('c', 'k', 'pending', ['a'], 1),
        node('d', 'k', 'pending', ['b']),
      ],
      groups: [],
    } as unknown as Plan;
    const procs = { alive: true, launches: [{ key: 'b', age_s: 5 }], python_tasks: [], max_workers: 1 } as unknown as Procs;
    const wf = run([row('a', 'k', 8, 8)], plan, procs, true, now);
    const [, b, c, d] = wf.kinds[0]!.tasks;
    expect(b!.bars).toEqual([{ start: now - 5000, end: null, tone: 'running', before: 0, row: null }]);
    expect(b!.wall).toBe(5);
    expect(c!.readySince).toBe(T0 + 8000);
    expect(d!.readySince).toBeNull();
    expect(wf.kinds[0]!.span).toEqual({ start: T0, end: null });
    expect(wf.end).toBe(now);
  });

  it('draws no running try for an attempt whose row came in before the plan and the processes said it ended', () => {
    const now = T0 + 10e3;
    const plan = { nodes: [node('a', 'k', 'running')], groups: [] } as unknown as Plan;
    // The attempt started at 2s and its row says it ended at 6s; the processes still list it.
    const procs = {
      alive: true,
      launches: [{ key: 'a', age_s: 8, started_at: iso(2) }],
      python_tasks: [],
      max_workers: 1,
    } as unknown as Procs;
    const stale = run([row('a', 'k', 6, 4)], plan, procs, true, now);
    expect(stale.kinds[0]!.tasks[0]!.bars.map((b) => [b.start - T0, b.end === null ? null : b.end - T0])).toEqual([[2000, 6000]]);
    // A next attempt, started after that row: its try runs.
    const next = { ...procs, launches: [{ key: 'a', age_s: 3, started_at: iso(7) }] } as unknown as Procs;
    const running = run([row('a', 'k', 6, 4, { ok: false, stop: 'error' })], plan, next, true, now);
    expect(running.kinds[0]!.tasks[0]!.bars.map((b) => b.end)).toEqual([T0 + 6000, null]);
  });
});
