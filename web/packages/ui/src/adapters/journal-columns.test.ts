// @vitest-environment happy-dom
import type { JournalRow } from '@contraagent/api';
import { render } from 'lit';
import { describe, expect, it } from 'vitest';
import { journalColumns } from './journal-columns.js';
import { customValue, customValues } from '../words/row-extras.js';

const row = (key: string, extra: Record<string, unknown> = {}): JournalRow => ({
  ts: '2026-10-14T00:00:01',
  key,
  kind: 'write',
  stop: 'completed',
  ok: true,
  wall_s: 1,
  ...extra,
});

describe('journalColumns', () => {
  it("adds a column per pipeline's own column, after the reason, named as written", () => {
    const rows = [row('write-a', { effect: 'new', lines: 3 }), row('write-b', { effect: { kind: 'merge' } })];
    const ctx = { run: 'r', outcomes: new Map(), journal: rows, rows };
    const plain = journalColumns(ctx);
    const cols = journalColumns({ ...ctx, extras: ['effect', 'lines'] });
    expect(cols.map((c) => c.id)).toEqual([...plain.map((c) => c.id), 'x:effect', 'x:lines']);
    const [effect, lines] = cols.slice(-2);
    expect(effect!.header).toBe('effect');
    expect(effect!.tip).toBe('Custom column (row_extras)');
    expect(rows.map((r) => effect!.text!(r))).toEqual(['new', '{"kind":"merge"}']);
    expect(rows.map((r) => lines!.text!(r))).toEqual(['3', '—']);
  });

  it("counts an attempt's safety stops in its reason, each stop's facts in the tooltip", () => {
    const rows = [
      row('write-a', { safety_stops: [{ part: 'tool', model: 'haiku', tool: 'WebFetch' }, { part: 'unread' }] }),
      row('write-b'),
    ];
    const reason = journalColumns({ run: 'r', outcomes: new Map(), journal: rows, rows }).find((c) => c.id === 'reason')!;
    const cell = (r: JournalRow) => {
      const box = document.createElement('div');
      render(reason.cell(r, 0), box);
      return box;
    };
    const mark = cell(rows[0]!).querySelector('[data-tone="attention"]');
    expect(mark!.textContent.trim()).toBe('2 safety stops');
    expect(mark!.getAttribute('title')).toBe(
      'A safety classifier stopped part of the agent session, and the session went on (safety_stops)\ntool request | haiku | WebFetch\nunrecognized',
    );
    expect(cell(rows[1]!).textContent).not.toContain('safety');
  });

  it('writes the cost reported, with how many sessions reported none on a line under it, and each hop in the tooltip', () => {
    const rows = [
      row('write-a', {
        cost_usd: 0.5,
        cost_unknown: 1,
        hops: [
          { model: 'opus', credential: 'ambient', cost_usd: 0.5, stop: 'error' },
          { model: 'gpt', credential: 'ambient', cost_usd: null, cost_unknown: 1, stop: 'completed' },
        ],
      }),
      row('write-b', { cost_unknown: 2 }),
      row('write-c', { cost_usd: 0.25 }),
    ];
    const cost = journalColumns({ run: 'r', outcomes: new Map(), journal: rows, rows }).find((c) => c.id === 'cost')!;
    const cell = (r: JournalRow) => {
      const box = document.createElement('div');
      render(cost.cell(r, 0), box);
      return box.querySelector('.cost')!;
    };
    const part = cell(rows[0]!);
    expect([...part.querySelectorAll('span')].map((s) => s.textContent)).toEqual(['$0.500', '1 not reported']);
    expect(part.getAttribute('title')).toBe(
      'opus | default | $0.500 | error\ngpt | default | not reported | done\nNot reported: agent sessions that ended with no cost reported; the cost is the sum of the others',
    );
    expect(cell(rows[1]!).textContent).toBe('not reported');
    expect(cell(rows[2]!).textContent).toBe('$0.250');
    expect(cell(rows[2]!).getAttribute('title')).toBe(
      'Money charged to the identity: what the coding agent reports on an API key, 0 on a subscription',
    );
  });

  it("writes the list-price estimate in the cost tooltip, the attempt's and each hop's, and the cost alone in the cell", () => {
    const rows = [
      row('write-a', {
        cost_usd: 0.5,
        list_price_usd: 0.8,
        hops: [
          { model: 'opus', credential: 'ambient', cost_usd: 0, list_price_usd: 0.8, stop: 'error' },
          { model: 'gpt', credential: 'ambient', cost_usd: 0.5, stop: 'completed' },
        ],
      }),
      row('write-b', { cost_usd: 0, list_price_usd: 0.25 }),
    ];
    const cost = journalColumns({ run: 'r', outcomes: new Map(), journal: rows, rows }).find((c) => c.id === 'cost')!;
    const cell = (r: JournalRow) => {
      const box = document.createElement('div');
      render(cost.cell(r, 0), box);
      return box.querySelector('.cost')!;
    };
    const tip =
      "At list price: what the agent sessions on a subscription would cost at the coding agents' list prices, not part of the cost";
    expect(cell(rows[0]!).textContent).toBe('$0.500');
    expect(cell(rows[0]!).getAttribute('title')).toBe(
      `opus | default | $0 | $0.800 at list price | error\ngpt | default | $0.500 | done\n$0.800 at list price\n${tip}`,
    );
    expect(cell(rows[1]!).textContent).toBe('$0');
    expect(cell(rows[1]!).getAttribute('title')).toBe(
      `Money charged to the identity: what the coding agent reports on an API key, 0 on a subscription\n$0.250 at list price\n${tip}`,
    );
  });

  it('writes flat rate for an attempt whose sessions all ran on a subscription, and for such a hop, in place of $0', () => {
    const flat = {
      model: 'opus',
      credential: 'plan',
      cost_usd: 0,
      billing: 'flat-rate',
      billing_from: 'agent',
      stop: 'completed',
    } as const;
    const rows = [
      row('write-a', { cost_usd: 0, list_price_usd: 0.8, hops: [flat] }),
      row('write-b', {
        cost_usd: 0.5,
        hops: [
          { ...flat, stop: 'rate_limited' },
          { model: 'gpt', credential: 'key', cost_usd: 0.5, billing: 'metered', billing_from: 'declared', stop: 'completed' },
        ],
      }),
    ];
    const cost = journalColumns({ run: 'r', outcomes: new Map(), journal: rows, rows }).find((c) => c.id === 'cost')!;
    const cell = (r: JournalRow) => {
      const box = document.createElement('div');
      render(cost.cell(r, 0), box);
      return box.querySelector('.cost')!;
    };
    const fromAgent = 'Flat rate: a subscription, charged no money for each call, as the coding agent judged from its host';
    expect(cell(rows[0]!).textContent).toBe('flat rate');
    expect(cell(rows[0]!).getAttribute('title')).toContain(fromAgent);
    expect(cell(rows[0]!).getAttribute('title')).toContain('$0.800 at list price');
    expect(cell(rows[1]!).textContent).toBe('$0.500');
    expect(cell(rows[1]!).getAttribute('title')!.split('\n')[0]).toBe('opus | plan | flat rate | rate limited');
  });

  it('names an identity every attempt shares once, in the header; the rows name it only when they differ', () => {
    const draw = (rows: JournalRow[]) => {
      const agent = journalColumns({ run: 'r', outcomes: new Map(), journal: rows, rows }).find((c) => c.id === 'agent')!;
      const box = document.createElement('div');
      render(agent.cell(rows[0]!, 0), box);
      return { agent, text: [...box.querySelectorAll('.two > span')].map((s) => s.textContent.trim()).join(' | ') };
    };
    const same = draw([
      row('write-a', { agent: 'claude', credential: 'ambient' }),
      row('write-b', { agent: 'claude', credential: 'ambient' }),
    ]);
    expect(same.agent.header).toBe('Agent, model');
    expect(same.agent.tip).toBe('Identity: default\nlocal credentials (ambient)');
    expect(same.text).toBe('claude');
    const two = draw([row('write-a', { agent: 'claude', credential: 'ambient' }), row('write-b', { agent: 'claude', credential: 'work' })]);
    expect(two.agent.header).toBe('Agent, model, identity');
    expect(two.text).toBe('claude | default');
  });

  it('names the worker of each attempt only in a run where one ran on a worker, none for the run host', () => {
    const draw = (rows: JournalRow[], at: number) => {
      const agent = journalColumns({ run: 'r', outcomes: new Map(), journal: rows, rows }).find((c) => c.id === 'agent')!;
      const box = document.createElement('div');
      render(agent.cell(rows[at]!, at), box);
      return [...box.querySelectorAll('.two > span')].map((s) => s.textContent.trim()).join(' | ');
    };
    const here = [row('write-a', { agent: 'claude', credential: 'ambient' })];
    expect(draw(here, 0)).toBe('claude');
    const mixed = [
      row('write-a', { agent: 'claude', credential: 'ambient', worker: 'gpu', hops: [{ route: 'hop 1/1 claude', worker: 'gpu' }] }),
      row('write-b', { agent: 'claude', credential: 'ambient' }),
    ];
    expect(draw(mixed, 0)).toBe('claude | Worker gpu');
    expect(draw(mixed, 1)).toBe('claude | Worker none');
  });
});

describe('customValue', () => {
  it('keeps text, writes numbers and booleans, and anything else as compact JSON', () => {
    expect([customValue('new'), customValue(0), customValue(false), customValue([1, 'a']), customValue(null), customValue('')]).toEqual([
      'new',
      '0',
      'false',
      '[1,"a"]',
      '—',
      '—',
    ]);
    expect(customValues({ a: 1, b: null, c: 'x' }, ['a', 'b', 'c', 'd'])).toEqual([
      ['a', '1'],
      ['c', 'x'],
    ]);
  });
});
