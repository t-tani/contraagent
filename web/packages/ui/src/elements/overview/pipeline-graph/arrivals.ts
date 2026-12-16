// The arrival orders of a flow call (`FlowCallNode.arrivals`): the items each `Arrivals` of
// its code gave, in order, as a task's chip with its emitted row, its question or its result, or
// a deadline, and a divider where a resume chose anew. A flow call's mark shows its own in its card; the top flow call's
// are a line above the graph.
import type { ArrivalOrder, FlowCallNode } from '@contraagent/api';
import { html, nothing } from 'lit';
import {
  arrivalOrderLabel,
  arrivalOrderTip,
  arrivedDeadlineText,
  arrivedDeadlineTip,
  arrivedItemText,
  chosenAnewText,
  chosenAnewTip,
  moreArrived,
} from '../../../words/flow-calls.js';
import { kindUnit } from '../../../words/format.js';
import { taskChip } from '../../shared/task-chip.js';
import type { PipelineHost } from './host.js';

/** How many items of an arrival order are listed at first; the rest open from their count. */
const SHOWN = 12;

/** The arrival orders of the flow call `id`; none for a flow call that has none. */
export const ordersOf = (h: PipelineHost, id: string): ArrivalOrder[] => h.plan.flow_calls?.find((f) => f.id === id)?.arrivals ?? [];

/** One item, a line: its place, the task's name (a link to it), and its emitted row, its question or its result; a deadline, of no task, alone. */
function arrivedItem(h: PipelineHost, order: ArrivalOrder, place: number) {
  const item = order.items[place]!;
  if (item.deadline) {
    return html`<li class="ar"><span class="n">${place + 1}</span><span class="what" title=${arrivedDeadlineTip()}>${arrivedDeadlineText()}</span></li>`;
  }
  const task = h.links.byKey.get(item.key);
  const chip = taskChip(h.el, task ? kindUnit(task) : item.key, task ?? { key: item.key });
  return html`<li class="ar"><span class="n">${place + 1}</span><span class="who">${chip}</span><span class="what">${arrivedItemText(item.row, item.ask)}</span></li>`;
}

/** The item at `place`, after a divider when a resume chose anew from it: the items from there came in the resumed run's order. */
function placed(h: PipelineHost, order: ArrivalOrder, place: number) {
  const divider =
    place === order.chosen_anew ? html`<li class="anew" title=${chosenAnewTip()}><span>${chosenAnewText()}</span></li>` : nothing;
  return html`${divider}${arrivedItem(h, order, place)}`;
}

/** The items from place `from` to place `to` (not included), each in its place. */
const items = (h: PipelineHost, order: ArrivalOrder, from: number, to: number) =>
  Array.from({ length: Math.max(0, to - from) }, (_, i) => placed(h, order, from + i));

/** The items from `from` to `to` folded: their count, which opens them. */
const folded = (h: PipelineHost, order: ArrivalOrder, from: number, to: number) =>
  to > from
    ? html`<li class="more"><details><summary>${moreArrived(to - from)}</summary><ol>${items(h, order, from, to)}</ol></details></li>`
    : nothing;

/**
 * One arrival order's items, a line each, in order: the first `SHOWN`, then the count of the
 * rest, which opens them. The item a resume chose anew from is always listed, in its place after
 * its divider, between the counts of the items around it.
 */
export function arrivedList(h: PipelineHost, order: ArrivalOrder) {
  const total = order.items.length;
  const anew = order.chosen_anew;
  const late = anew !== null && anew !== undefined && anew >= SHOWN && anew < total ? anew : null;
  const tail =
    late === null
      ? folded(h, order, SHOWN, total)
      : html`${folded(h, order, SHOWN, late)}${placed(h, order, late)}${folded(h, order, late + 1, total)}`;
  return html`<ol class="arrived" title=${arrivalOrderTip()}>${items(h, order, 0, Math.min(SHOWN, total))}${tail}</ol>`;
}

/** The arrival orders of the top flow calls, which no mark stands for: a line each, above the graph. */
export function arrivalsLine(h: PipelineHost) {
  const tops: FlowCallNode[] = (h.plan.flow_calls ?? []).filter((f) => f.parent === null && f.arrivals?.length);
  if (!tops.length) return nothing;
  const many = tops.reduce((n, f) => n + (f.arrivals?.length ?? 0), 0) > 1;
  return tops.flatMap((f) =>
    (f.arrivals ?? []).map(
      (order) =>
        html`<div class="arrivals"><span class="meta">${arrivalOrderLabel(order.number, many)}</span> ${arrivedList(h, order)}</div>`,
    ),
  );
}
