// A cost as every view shows it: what the coding agents reported (`cost_usd`, null when
// none did) and how many agent sessions reported no cost (`cost_unknown`). Such a cost is
// not known, never 0: with any, the cost shown is a lower bound, and the count stands beside it.
import { msg, str } from '@lit/localize';
import { facts, usd } from './format.js';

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
