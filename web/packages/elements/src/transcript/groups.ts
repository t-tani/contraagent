// Runs of calls that only read: three or more `read`, `grep` and `glob` calls
// in a row that all returned fold into one line, which opens on the calls.
import type { ToolCard, TranscriptItem } from './types.js';

/** The fewest calls in a row that fold. */
export const GROUP_MIN = 3;

const READS = new Set(['read']);
const SEARCHES = new Set(['grep', 'glob']);

/** Calls in a row that only read, folded into one line: its id is `group:<first card's id>`. */
export interface CallGroup {
  type: 'group';
  id: string;
  cards: readonly ToolCard[];
  reads: number;
  searches: number;
}

/** What a section shows, in order: its items, with each run of calls that only read as one group. */
export type Entry = TranscriptItem | CallGroup;

/** A call that may fold: a read or a search (not of the web) that returned. */
function folds(it: TranscriptItem): it is ToolCard {
  return it.type === 'tool' && it.status === 'ok' && !it.query && !it.page && (READS.has(it.icon) || SEARCHES.has(it.icon));
}

/** `items` with each run of `GROUP_MIN` or more calls that only read as one group. */
export function groupCalls(items: readonly TranscriptItem[]): Entry[] {
  const out: Entry[] = [];
  let run: ToolCard[] = [];
  const flush = () => {
    if (run.length >= GROUP_MIN) {
      const reads = run.filter((c) => READS.has(c.icon)).length;
      out.push({ type: 'group', id: `group:${run[0]!.id}`, cards: run, reads, searches: run.length - reads });
    } else out.push(...run);
    run = [];
  };
  for (const it of items) {
    if (folds(it)) run.push(it);
    else {
      flush();
      out.push(it);
    }
  }
  flush();
  return out;
}
