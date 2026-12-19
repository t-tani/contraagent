// A cost as every view shows it: the money the agent sessions were charged, as the coding
// agents reported it (`cost_usd`, null when none did; 0 for a session on a subscription), and
// how many agent sessions reported no cost (`cost_unknown`). Such a cost is not known, never 0:
// with any, the cost shown is a lower bound, and the count stands beside it. The list-price
// estimate of the sessions on a subscription (`list_price_usd`) is never a cost: it stands
// apart from it, in words of its own. A session on a subscription shows `flat rate` in place of
// its cost of 0, so a cost of 0 that its billing explains reads apart from one that use explains.
import { msg, str } from '@lit/localize';
import { facts, usd } from './format.js';

/** What a cost is, for a tooltip: the money charged to the identity, 0 on a subscription. */
export const costMeaning = (): string =>
  msg('Money charged to the identity: what the coding agent reports on an API key, 0 on a subscription');

/** The value of a cost no agent session reported. */
export const notReported = (): string => msg('not reported', { desc: 'A cost: no agent session reported one' });

/** What of a cost is not reported, the number first: `3 not reported` (agent sessions), `$0.70 not reported` (an amount). */
export const notReportedPart = (what: number | string): string => msg(str`${what} not reported`);

/** A cost in words, in the two parts a narrow cell or a tile shows on two lines. */
export interface CostWords {
  /** The cost reported: `$1.20`; `not reported` when no session reported one; '—' for nothing to report (a Python task). */
  value: string;
  /** How many sessions reported none, beside a cost: `3 not reported`; '' when there is none, or no cost beside it. */
  rest: string;
  /** What `not reported` means, for a tooltip; '' when every session reported a cost. */
  tip: string;
}

/** What `not reported` means, for a tooltip; `beside` a cost reported, what that cost holds. */
export const notReportedTip = (beside: boolean): string =>
  beside
    ? msg('Not reported: agent sessions that ended with no cost reported; the cost is the sum of the others')
    : msg('Not reported: agent sessions that ended with no cost reported');

/** A cost (`cost_usd`) and the agent sessions that reported none (`cost_unknown`), in words. */
export function costWords(cost: number | null | undefined, unknown: number | null | undefined = 0): CostWords {
  if (!unknown) return { value: usd(cost), rest: '', tip: '' };
  if (cost === null || cost === undefined) return { value: notReported(), rest: '', tip: notReportedTip(false) };
  return { value: usd(cost), rest: notReportedPart(unknown), tip: notReportedTip(true) };
}

/** A cost in one line: `$1.20`; `$1.20 | 3 not reported`; `not reported`; '—' for nothing to report. */
export function costText(cost: number | null | undefined, unknown: number | null | undefined = 0): string {
  const w = costWords(cost, unknown);
  return facts(w.value, w.rest);
}

/** A cost as one fact of a line (`costText`): '' for nothing to report, so the line leaves it out. */
export const costFact = (cost: number | null | undefined, unknown: number | null | undefined = 0): string =>
  (cost === null || cost === undefined) && !unknown ? '' : costText(cost, unknown);

/** What a cost's `not reported` means, for a tooltip (`costWords`); '' when every session reported a cost. */
export const costTip = (cost: number | null | undefined, unknown: number | null | undefined = 0): string => costWords(cost, unknown).tip;

/**
 * A list-price estimate (`list_price_usd`), apart from the cost: `$0.42 at list price`; '' when no session reported
 * one. What agent sessions on a subscription would cost at the coding agents' list prices: never in the cost.
 */
export const listPriceFact = (v: number | null | undefined): string =>
  v === null || v === undefined
    ? ''
    : msg(str`${usd(v)} at list price`, {
        desc: 'A list-price estimate: what agent sessions on a subscription would cost at list prices, not a cost',
      });

/** What `at list price` means, for a tooltip; '' when no session reported an estimate. */
export const listPriceTip = (v: number | null | undefined): string =>
  v === null || v === undefined
    ? ''
    : msg("At list price: what the agent sessions on a subscription would cost at the coding agents' list prices, not part of the cost");

/** An agent session's cost and its billing, as a hop records them (`Hop.billing`, `Hop.billing_from`). */
export interface Billed {
  cost_usd?: number | null;
  cost_unknown?: number | null;
  billing?: 'metered' | 'flat-rate' | null;
  billing_from?: 'declared' | 'agent' | null;
}

/** Whether every agent session of `hops` ran on a subscription: their cost is 0 by their billing. */
export const allFlatRate = (hops: readonly Billed[]): boolean => hops.length > 0 && hops.every((h) => h.billing === 'flat-rate');

/** The value in place of the cost of agent sessions on a subscription, which is 0. */
export const flatRate = (): string =>
  msg('flat rate', { desc: 'A cost: the agent sessions ran on a subscription, charged no money for each call' });

/** What `flat rate` means and where each billing came from, for a tooltip: one line per source. */
export function flatRateTip(hops: readonly Billed[]): string {
  const from = new Set(hops.map((h) => h.billing_from ?? 'agent'));
  return [
    from.has('declared') ? msg('Flat rate: a subscription, charged no money for each call, as declared in the config') : '',
    from.has('agent') ? msg('Flat rate: a subscription, charged no money for each call, as the coding agent judged from its host') : '',
  ]
    .filter(Boolean)
    .join('\n');
}

/** The cost of the agent sessions `hops` (`costWords`), or `flat rate` when every one ran on a subscription. */
export const billedWords = (hops: readonly Billed[], cost: number | null | undefined, unknown: number | null | undefined = 0): CostWords =>
  allFlatRate(hops) ? { value: flatRate(), rest: '', tip: flatRateTip(hops) } : costWords(cost, unknown);

/** The cost of the agent sessions `hops` in one line (`costText`), or `flat rate` when every one ran on a subscription. */
export function billedText(hops: readonly Billed[], cost: number | null | undefined, unknown: number | null | undefined = 0): string {
  const w = billedWords(hops, cost, unknown);
  return facts(w.value, w.rest);
}

/** The cost of the agent sessions `hops` as one fact of a line (`billedText`): '' for nothing to report. */
export const billedFact = (hops: readonly Billed[], cost: number | null | undefined, unknown: number | null | undefined = 0): string =>
  allFlatRate(hops) ? flatRate() : costFact(cost, unknown);
