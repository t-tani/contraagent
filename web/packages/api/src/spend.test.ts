import { describe, expect, it } from 'vitest';
import { rowSpend, spendByKind, spendByTask, spendOf, totalTokens } from './spend.js';
import type { JournalRow } from './types.js';

const row = (key: string, kind: string, cost: number | null, input = 0, output = 0): JournalRow => ({
  ts: '2026-10-11T00:00:00',
  key,
  kind,
  stop: 'completed',
  ok: true,
  ...(cost === null ? {} : { cost_usd: cost }),
  ...(input || output ? { usage: { input, output, cache_read: 10, cache_creation: 5, calls: 1 } } : {}),
});

describe('spend', () => {
  const journal = [
    row('s-a', 's', 0.03, 100, 20),
    row('s-a', 's', 0.01, 50, 10), // a retry of the same task
    row('r-a', 'r', 0.02, 80, 30),
    row('python:p', 'p', null), // a Python task: reports nothing
  ];

  it('adds tokens and cost, and is null when nothing was reported', () => {
    expect(spendOf(journal)).toMatchObject({ input: 230, output: 60, cache_read: 30, cache_creation: 15, calls: 3, reported: 3 });
    expect(spendOf(journal)?.cost).toBeCloseTo(0.06);
    expect(rowSpend(row('python:p', 'p', null))).toBeNull();
    expect(totalTokens(spendOf(journal)!)).toBe(335);
  });

  it('counts the rounds that reported no cost apart, never as a cost of 0', () => {
    const codex = (key: string, unknown: number): JournalRow => ({ ...row(key, 'c', null), cost_unknown: unknown });
    // Every round of no cost: the cost stays null, the count says how many.
    expect(spendOf([codex('c-a', 2)])).toMatchObject({ cost: null, unknown: 2, reported: 1 });
    // Some rounds of no cost: the cost is what the others reported, a lower bound.
    const part = spendOf([...journal, codex('c-a', 1)]);
    expect(part?.cost).toBeCloseTo(0.06);
    expect(part?.unknown).toBe(1);
    expect(spendOf(journal)?.unknown).toBe(0);
    const kinds = spendByKind([...journal, codex('c-a', 3)]);
    expect(kinds.find((g) => g.id === 'c')?.spend).toMatchObject({ cost: null, unknown: 3 });
    expect(kinds.at(-1)?.id).toBe('c');
  });

  it('sums the list-price estimate apart from the cost, null when no row reported one', () => {
    const flat = (key: string, listPrice: number): JournalRow => ({ ...row(key, 'c', 0), list_price_usd: listPrice });
    const s = spendOf([...journal, flat('c-a', 0.3), flat('c-b', 0.12)]);
    expect(s?.cost).toBeCloseTo(0.06);
    expect(s?.listPrice).toBeCloseTo(0.42);
    expect(spendOf(journal)?.listPrice).toBeNull();
  });

  it('groups per task and per kind, most expensive first, with the share of the run', () => {
    expect(spendByTask(journal).map((g) => [g.id, Number(g.spend.cost?.toFixed(2))])).toEqual([
      ['s-a', 0.04],
      ['r-a', 0.02],
    ]);
    const kinds = spendByKind(journal);
    expect(kinds.map((g) => g.id)).toEqual(['s', 'r']);
    expect(kinds[0]?.share).toBeCloseTo(2 / 3);
  });
});
