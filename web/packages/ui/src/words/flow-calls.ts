// Where a flow call stopped (`FlowCallNode.raised_at`, `raised_by`), and the tasks it
// created that no flow awaited (`FlowCallNode.unawaited`).
import { runRelative, type FlowCallNode } from '@contraagent/api';
import { msg, str } from '@lit/localize';
import { resumedRunText } from './emitted.js';

/** `module.qualname` as the graph names a function: its last part. */
const shortFn = (fn: string): string => fn.slice(fn.lastIndexOf('.') + 1) || fn;

/** Where an exception left a flow call's own code: `flow.py:42`; '' when not recorded. */
export function raisedWhere(f: Pick<FlowCallNode, 'raised_at'>, run = ''): string {
  const at = f.raised_at;
  return at ? `${runRelative(at.file, run)}:${at.line}` : '';
}

/** On the failed task: "This failure stopped review_loop at flow.py:42" (without a place: "This failure stopped review_loop"). */
export function stoppedAt(f: FlowCallNode, run = ''): string {
  const fn = shortFn(f.function);
  const where = raisedWhere(f, run);
  return where ? msg(str`This failure stopped ${fn} at ${where}`) : msg(str`This failure stopped ${fn}`);
}

/** On a flow call that raised: "Stopped at flow.py:42" with the failed task's name, or its own error. */
export function stoppedHere(f: FlowCallNode, by: string, run = ''): string {
  const where = raisedWhere(f, run);
  if (by) return where ? msg(str`Stopped at ${where} by the failure of ${by}`) : msg(str`Stopped by the failure of ${by}`);
  return where ? msg(str`Stopped at ${where}`) : '';
}

/** A count of a top flow call's unawaited tasks: "2 tasks not awaited". */
export function unawaitedCount(n: number): string {
  return n === 1 ? msg('1 task not awaited') : msg(str`${n} tasks not awaited`);
}

/** The tooltip of unawaited tasks. */
export const unawaitedTip = (): string =>
  msg('Tasks whose result no flow awaited, ordered a task after or returned (unawaited); they ran for their output files and changes');

/** The row of one arrival order of a flow call (`FlowCallNode.arrivals`): numbered from 1 when the flow call has more than one. */
export const arrivalOrderLabel = (number: number, many: boolean): string =>
  many
    ? msg(str`Arrival order ${number + 1}`)
    : msg('Arrival order', { desc: 'The order in which the rows and results of several tasks reached a flow call' });

/** What an arrival order is, as its tooltip names it: the code that makes one. */
export const arrivalOrderTip = (): string => 'contraagent.arrivals';

/**
 * An item of an arrival order: a row the task emitted, numbered from 1 as the task's emitted rows are,
 * a question it asked, numbered from 1 as its questions are, or the task's result.
 */
export const arrivedItemText = (row: number | null | undefined, ask?: number | null): string =>
  ask !== null && ask !== undefined
    ? msg(str`question #${ask + 1}`)
    : row === null || row === undefined
      ? msg('result', { desc: 'An item of an arrival order: the result of a task' })
      : msg(str`emitted row ${row + 1}`);

/** An item of an arrival order that is of no task: the deadline of a time box (`contraagent.time_box`), which arrived. */
export const arrivedDeadlineText = (): string =>
  msg('deadline', { desc: 'An item of an arrival order: the deadline of a time box of flow code (contraagent.time_box), which arrived' });

/** The tooltip of a deadline in an arrival order: the API of a time box. */
export const arrivedDeadlineTip = (): string => 'contraagent.time_box';

/** The divider before the first item a resume chose anew: the items from there came in the resumed run's own order. */
export const chosenAnewText = (): string => resumedRunText();

/** The divider's tooltip: the field that holds its place. */
export const chosenAnewTip = (): string => 'chosen_anew';

/** The items of an arrival order past those shown: `+12`. */
export const moreArrived = (n: number): string => msg(str`+${n}`);
