// A time box of flow code (`async with contraagent.time_box(seconds)`), in words: the function
// node of the pipeline graph and its flow calls show the boxes they entered.
import type { TimeBoxRecord } from '@contraagent/api';
import { msg, str } from '@lit/localize';
import { factList, facts, fmtDur, listText, localTime } from './format.js';

/** A box's terms: `45m 00s | finishing time 15m 00s | finishing kinds: lint_fixer, report`. */
export function timeBoxFacts(box: TimeBoxRecord): string {
  const kinds = box.finishing_kinds ?? [];
  return facts(
    fmtDur(box.deadline_s),
    box.grace_s && kinds.length ? msg(str`finishing time ${fmtDur(box.grace_s)}`) : '',
    kinds.length ? msg(str`finishing kinds: ${listText(kinds)}`) : '',
  );
}

/** When a box's deadline falls, as an absolute time: `10/14 11:16:00`. */
export const deadlineAtText = (iso: string): string => localTime(iso, true);

/** One box a flow call entered, on its row: its deadline as an absolute time, then its length. */
export const timeBoxLine = (box: TimeBoxRecord): string[] => factList(deadlineAtText(box.deadline), fmtDur(box.deadline_s));

/** The row of one of the `count` boxes a flow call entered: Deadline, or Deadline 2 when it entered more than one. */
export const timeBoxLabel = (box: TimeBoxRecord, count: number): string =>
  count > 1 ? msg(str`Deadline ${box.number + 1}`) : msg('Deadline');

/** The tooltip of a deadline row: the term, in code. */
export const timeBoxTip = (): string => msg('A deadline over a block of flow code (time_box)');
