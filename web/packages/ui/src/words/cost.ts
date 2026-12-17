// A cost as every view shows it: the money the agent sessions were charged, as the coding
// agents reported it (`cost_usd`, null when none did; 0 for a session on a subscription), and
// how many agent sessions reported no cost (`cost_unknown`). Such a cost is not known, never 0:
// with any, the cost shown is a lower bound, and the count stands beside it. The list-price
// estimate of the sessions on a subscription (`list_price_usd`) is never a cost: it stands
// apart from it, in words of its own.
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
