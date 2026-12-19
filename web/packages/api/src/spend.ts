// What the coding agents spent: tokens and cost, summed per attempt, task, kind
// and run from the journal. A row without usage or cost (a Python task, a task
// that never started) adds nothing and is not counted as zero; a launch round
// that reported no cost is counted apart (`unknown`), never as zero, and so is
// the list-price estimate of the rounds on a subscription (`listPrice`). Pure.
import type { JournalRow, ModelUsage } from './types.js';

export interface Spend {
  input: number;
  output: number;
  /** Input served from the prompt cache. */
  cache_read: number;
  /** Input written to the prompt cache. */
  cache_creation: number;
  /** API calls. */
  calls: number;
  /** USD as the coding agents report it; null when no row reported a cost. With `unknown`, a lower bound. */
  cost: number | null;
  /** Launch rounds that reported no cost (`cost_unknown`): their cost is not known, and not in `cost`. */
  unknown: number;
  /** USD the rounds on a flat-rate login would cost at the coding agents' list prices (`list_price_usd`), never in `cost`; null when no row reported one. */
  listPrice: number | null;
  /** Rows that reported tokens, a cost, rounds of no cost, or a list-price estimate. */
  reported: number;
}

export const emptySpend = (): Spend => ({
  input: 0,
  output: 0,
  cache_read: 0,
  cache_creation: 0,
  calls: 0,
  cost: null,
  unknown: 0,
  listPrice: null,
  reported: 0,
});

/** Every token of a spend: input, output and both cache kinds. */
export const totalTokens = (s: Spend): number => s.input + s.output + s.cache_read + s.cache_creation;

/** Add one row's usage and cost to `s` (in place); returns `s`. */
export function addRow(s: Spend, r: JournalRow): Spend {
  const u = r.usage;
  const unknown = r.cost_unknown ?? 0;
  const listPrice = r.list_price_usd ?? null;
  if (!u && (r.cost_usd === null || r.cost_usd === undefined) && !unknown && listPrice === null) return s;
  if (u) {
    s.input += u.input ?? 0;
    s.output += u.output ?? 0;
    s.cache_read += u.cache_read ?? 0;
    s.cache_creation += u.cache_creation ?? 0;
    s.calls += u.calls ?? 0;
  }
  if (r.cost_usd !== null && r.cost_usd !== undefined) s.cost = (s.cost ?? 0) + r.cost_usd;
  s.unknown += unknown;
  if (listPrice !== null) s.listPrice = (s.listPrice ?? 0) + listPrice;
  s.reported++;
  return s;
}

/** The spend of some rows; null when none of them reported any. */
export function spendOf(rows: readonly JournalRow[]): Spend | null {
  const s = emptySpend();
  for (const r of rows) addRow(s, r);
  return s.reported ? s : null;
}

/** One row's spend; null when it reported none. */
export const rowSpend = (r: JournalRow): Spend | null => spendOf([r]);

export interface SpendGroup {
  /** A task key, or a kind. */
  id: string;
  kind: string;
  unit: string;
  spend: Spend;
  /** The group's reported cost as a fraction (0..1) of the run's; null when the run reported none. */
  share: number | null;
}

function group(journal: readonly JournalRow[], idOf: (r: JournalRow) => string): SpendGroup[] {
  const by = new Map<string, SpendGroup>();
  const total = emptySpend();
  for (const r of journal) {
    addRow(total, r);
    const id = idOf(r);
    let g = by.get(id);
    if (!g) {
      g = { id, kind: r.kind, unit: r.unit ?? '', spend: emptySpend(), share: null };
      by.set(id, g);
    }
    addRow(g.spend, r);
  }
  const out = [...by.values()].filter((g) => g.spend.reported);
  for (const g of out) g.share = total.cost ? (g.spend.cost ?? 0) / total.cost : null;
  // Most expensive first, by the cost reported; by tokens when no cost was reported.
  return out.sort((a, b) => (b.spend.cost ?? 0) - (a.spend.cost ?? 0) || totalTokens(b.spend) - totalTokens(a.spend));
}

/** Spend per task (key), most expensive first. */
export const spendByTask = (journal: readonly JournalRow[]): SpendGroup[] => group(journal, (r) => r.key);

/** Spend per kind, most expensive first. */
export const spendByKind = (journal: readonly JournalRow[]): SpendGroup[] => group(journal, (r) => r.kind).map((g) => ({ ...g, unit: '' }));

/** What a model's use is measured by: its cost, its tokens, its time, its agent sessions. */
export type ModelMeasure = 'cost' | 'tokens' | 'time' | 'sessions';

/** Every token a model's sessions used: input, output and both cache kinds. */
export const modelTokens = (m: ModelUsage): number => (m.input ?? 0) + (m.output ?? 0) + (m.cache_read ?? 0) + (m.cache_creation ?? 0);

/** A model's use by `measure`; null for a cost no session on it reported. */
export function modelValue(m: ModelUsage, measure: ModelMeasure): number | null {
  switch (measure) {
    case 'cost':
      return m.cost_usd ?? null;
    case 'tokens':
      return modelTokens(m);
    case 'time':
      return m.wall_s ?? 0;
    case 'sessions':
      return m.sessions;
  }
}

/** The measures some of `models` has a value for, in the order a reader picks them. */
export const modelMeasures = (models: readonly ModelUsage[]): ModelMeasure[] =>
  (['cost', 'tokens', 'time', 'sessions'] as const).filter((x) => models.some((m) => (modelValue(m, x) ?? 0) > 0));
