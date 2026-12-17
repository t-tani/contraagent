import { deriveRun, type JournalRow, type Stop } from '@contraagent/api';
import type { StatTile } from '@contraagent/elements/tiles';
import { describe, expect, it } from 'vitest';
import { kpiAction, kpiTiles, kpis, unreportedCost } from './kpi-tiles.js';

const row = (key: string, extra: Partial<JournalRow> = {}): JournalRow => ({
  ts: '2026-10-11T10:00:00Z',
  key,
  kind: 'k',
  stop: 'completed',
  ok: true,
  ...extra,
});

describe('kpis', () => {
  it('counts tries that ran: a refusal is no try, no session and no failure', () => {
    const k = kpis([
      row('a', { wall_s: 2 }),
      row('b', { executor: 'python', wall_s: 1 }),
      row('c', { stop: 'timeout', ok: false, wall_s: 1 }),
      row('c', { attempt: 1, rounds: 3, hops: [{}, {}] }),
      row('d', { stop: 'invalid_input', ok: false }),
    ]);
    expect(k).toEqual({
      attempts: 4,
      python: 1,
      launches: 3,
      bad: 1,
      launchWall: 3,
      pythonWall: 1,
      retries: 1,
      retriedTasks: 1,
      fixups: 2,
      fixupTasks: 1,
      switches: 1,
      switchTasks: 1,
      retriedKeys: ['c'],
      fixupKeys: ['c'],
      switchKeys: ['c'],
    });
  });

  it('counts a retry only after a try that ran and failed: refused, then done, is no retry', () => {
    const k = kpis([row('a', { stop: 'invalid_input', ok: false }), row('a', { attempt: 1 })]);
    expect(k).toMatchObject({ attempts: 1, bad: 0, retries: 0, retriedTasks: 0, retriedKeys: [] });
  });
});

// The tiles: neutral by default; only a problem count above 0 takes a status colour.
describe('kpiTiles', () => {
  const r = (key: string, stop: Stop, extra: Partial<JournalRow> = {}): JournalRow => ({
    ts: '2026-10-11T00:00:01',
    key,
    kind: key.split('-')[0]!,
    unit: key.split('-')[1] ?? '',
    stop,
    ok: stop === 'completed',
    wall_s: 1.5,
    executor: 'agent',
    cost_usd: 0.01,
    ...extra,
  });
  const tiles = (journal: JournalRow[]) => new Map(kpiTiles(journal, deriveRun(journal)).map((t) => [t.id, t]));
  const line = (t: StatTile | undefined) =>
    (t?.sub ?? [])
      .flat()
      .map((f) => (typeof f === 'string' ? f : f.text))
      .filter(Boolean)
      .join(' | ');

  it('keeps the total neutral when a task failed, and colours the failed count', () => {
    const t = tiles([
      r('prepare-a', 'completed'),
      r('prepare-b', 'error'),
      r('review-a', 'completed', {
        hops: [
          { model: 'a', stop: 'rate_limited' },
          { model: 'b', stop: 'completed' },
        ] as JournalRow['hops'],
      }),
    ]);
    expect(t.get('tasks')?.tone).toBeUndefined();
    expect(t.get('tasks')?.sub?.[0]).toContainEqual({ text: '1 failed', tone: 'failed' });
    expect(t.get('bad')?.tone).toBe('failed');
    expect(t.get('bad')?.action?.id).toBe('history:bad');
    // measures and counts that are not problems never take a colour
    for (const id of ['attempts', 'cost', 'tokens', 'wall', 'retry', 'ct', 'fo']) expect(t.get(id)?.tone ?? 'neutral', id).toBe('neutral');
  });

  it('shows a 0 neutral, with no line under it and no link', () => {
    const t = tiles([r('prepare-a', 'completed')]);
    expect(t.get('bad')?.tone).toBe('neutral');
    expect(t.get('notstarted')?.tone).toBe('neutral');
    for (const id of ['bad', 'notstarted', 'retry', 'ct', 'fo']) {
      expect(line(t.get(id)), id).toBe('');
      expect(t.get(id)?.action, id).toBeUndefined();
    }
  });

  it('names the one task a count belongs to; counts the tasks only when they differ from the value', () => {
    const switched = {
      hops: [
        { model: 'a', stop: 'rate_limited' },
        { model: 'b', stop: 'completed' },
      ] as JournalRow['hops'],
    };
    const one = tiles([r('prepare-a', 'error'), r('prepare-a', 'error', { attempt: 1 }), r('prepare-a', 'completed', { attempt: 2 })]);
    expect(one.get('retry')?.value).toBe(2);
    expect(line(one.get('retry'))).toBe('prepare · a');
    const two = tiles([r('prepare-a', 'completed', switched), r('prepare-b', 'completed', switched)]);
    expect(two.get('fo')?.value).toBe(2);
    expect(line(two.get('fo'))).toBe('');
    const twice = tiles([
      r('prepare-a', 'completed', { hops: [...switched.hops!, { model: 'c', stop: 'completed' }] }),
      r('prepare-b', 'completed', switched),
    ]);
    expect(twice.get('fo')?.value).toBe(3);
    expect(line(twice.get('fo'))).toBe('2 tasks with model switches');
  });

  it('names the kind with the highest cost, unless asked not to', () => {
    const journal = [r('prepare-a', 'completed'), r('review-a', 'completed', { cost_usd: 0.05 })];
    expect(line(kpiTiles(journal, deriveRun(journal)).find((t) => t.id === 'cost'))).toContain('Highest cost: review');
    expect(line(kpiTiles(journal, deriveRun(journal), { highestCost: false }).find((t) => t.id === 'cost'))).toBe('');
  });

  it('shows the cost reported, and how many sessions reported none under it; not reported when none reported one', () => {
    const cost = (journal: JournalRow[], runSpend?: { max_run_spend_usd: number; spent_usd: number; unknown_usd?: number }) =>
      kpiTiles(journal, deriveRun(journal), { highestCost: false, runSpend }).find((t) => t.id === 'cost');
    const part = cost([r('review-a', 'completed', { cost_usd: 1.2 }), r('review-b', 'completed', { cost_usd: null, cost_unknown: 3 })]);
    expect(part?.value).toBe('$1.20');
    expect(part?.sub).toEqual([['3 not reported']]);
    expect(part?.tip).toContain('the cost is the sum of the others');
    const none = cost([r('review-a', 'completed', { cost_usd: null, cost_unknown: 2 })]);
    expect(none?.value).toBe('not reported');
    expect(line(none)).toBe('');
    expect(none?.tip).toContain('Not reported: agent sessions that ended with no cost reported');
    // Under a run cost limit, its line stays first.
    const limited = cost([r('review-a', 'completed', { cost_usd: 1.2, cost_unknown: 1 })], { max_run_spend_usd: 20, spent_usd: 1.2 });
    expect(line(limited)).toBe('$1.20 of the $20.00 run cost limit | 1 not reported');
    expect(limited?.sub?.[1]).toEqual(['1 not reported']);
    // Every session reported a cost: no mark.
    expect(cost([r('review-a', 'completed', { cost_usd: 1.2 })])?.tip).toBe(
      'Money charged to the identity: what the coding agent reports on an API key, 0 on a subscription',
    );
  });

  it('shows the list-price estimate of the sessions on a subscription under the cost, never in it', () => {
    const cost = (journal: JournalRow[]) => kpiTiles(journal, deriveRun(journal), { highestCost: false }).find((t) => t.id === 'cost');
    const flat = cost([
      r('review-a', 'completed', { cost_usd: 0, list_price_usd: 0.3 }),
      r('review-b', 'completed', { cost_usd: 0.5, cost_unknown: 1 }),
      r('review-c', 'completed', { cost_usd: 0, list_price_usd: 0.12 }),
    ]);
    expect(flat?.value).toBe('$0.500');
    expect(flat?.sub).toEqual([['1 not reported'], ['$0.420 at list price']]);
    expect(flat?.tip).toContain(
      "At list price: what the agent sessions on a subscription would cost at the coding agents' list prices, not part of the cost",
    );
    // No session reported an estimate: no line and no tip for one.
    const metered = cost([r('review-a', 'completed', { cost_usd: 1.2 })]);
    expect(line(metered)).toBe('');
    expect(metered?.tip).not.toContain('list price');
  });

  it('says first what the run counted against its run cost limit, in the attention tone once it reached it, and what of it no session reported', () => {
    const journal = [r('review-a', 'completed', { cost_usd: 1.5 })];
    const cost = (spent: number, unknown = 0) =>
      kpiTiles(journal, deriveRun(journal), {
        highestCost: false,
        runSpend: { max_run_spend_usd: 20, spent_usd: spent, unknown_usd: unknown },
      }).find((t) => t.id === 'cost');
    expect(line(cost(1.5))).toBe('$1.50 of the $20.00 run cost limit');
    expect(cost(1.5)?.sub?.[0]?.[0]).toEqual({ text: '$1.50 of the $20.00 run cost limit', tone: 'neutral' });
    expect(cost(1.5)?.tip).toContain('max_run_spend_usd');
    expect(cost(1.5)?.tip).not.toContain('Not reported');
    // The run counted $18.90 for sessions that reported no cost: sessions a cut run ended, at the limit each was given.
    expect(cost(20.4, 18.9)?.sub?.[0]).toEqual([
      { text: '$20.40 of the $20.00 run cost limit', tone: 'attention' },
      { text: '$18.90 not reported', tone: 'attention' },
    ]);
    expect(cost(20.4, 18.9)?.tip).toContain('Not reported');
    expect(cost(1.5)?.tip).toContain('the runs it resumes from included');
    // What the runs a run resumes from spent counts against its limit, and is no unreported cost of its own.
    expect(line(cost(9.5))).toBe('$9.50 of the $20.00 run cost limit');
    expect(unreportedCost({ max_run_spend_usd: 20, spent_usd: 3 })).toBe(0);
    expect(unreportedCost({ max_run_spend_usd: 20, spent_usd: 1.504, unknown_usd: 0.004 })).toBe(0);
    expect(unreportedCost({ max_run_spend_usd: 20, spent_usd: 4, unknown_usd: 2.5 })).toBe(2.5);
  });

  it('counts done and done after retrying as done; skipped apart; a refusal then done is done', () => {
    const t = tiles([
      r('prepare-a', 'completed'),
      r('prepare-b', 'error'),
      r('prepare-b', 'completed', { attempt: 1 }),
      r('prepare-c', 'invalid_input'),
      r('prepare-c', 'completed', { attempt: 1 }),
      r('prepare-d', 'skipped'),
    ]);
    expect(line(t.get('tasks'))).toContain('3 done');
    expect(line(t.get('tasks'))).toContain('1 skipped');
    // one retried task: its link opens it
    expect(t.get('retry')?.action).toEqual({ id: 'task:prepare-b', label: 'prepare · b' });
  });

  it('marks tasks not started as attention, with the cause', () => {
    const t = tiles([
      r('prepare-a', 'completed'),
      r('summarize-a', 'invalid_input', { reason: 'invalid input: x.json: required input is missing' }),
    ]);
    expect(t.get('notstarted')?.tone).toBe('attention');
    expect(line(t.get('notstarted'))).toBe('Input missing');
    expect(t.get('tasks')?.tone).toBeUndefined();
  });
});

describe('kpiAction', () => {
  it('opens one task, or the history filtered by a stop', () => {
    expect(kpiAction('task:a-b:c')).toEqual({ key: 'a-b:c' });
    expect(kpiAction('history:invalid_input')).toEqual({ stop: 'invalid_input' });
  });
});
