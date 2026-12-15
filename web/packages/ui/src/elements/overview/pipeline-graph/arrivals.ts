// The arrival orders of a flow call (`FlowCallNode.arrivals`): the items each `Arrivals` of
// its code gave, in order, as a task's chip with its emitted row or its result. A flow call's
// mark shows its own in its card; the top flow call's are a line above the graph.
import type { ArrivalOrder, FlowCallNode } from '@contraagent/api';
import { html, nothing } from 'lit';
import {
  arrivalOrderLabel,
  arrivalOrderTip,
  arrivedItemText,
  chosenAnewText,
  chosenAnewTip,
  moreArrived,
} from '../../../words/flow-calls.js';
import { kindUnit } from '../../../words/format.js';
import { taskChip } from '../../shared/task-chip.js';
import type { PipelineHost } from './host.js';

/** How many items of an arrival order are listed; the rest are counted. */
const SHOWN = 12;

/** The arrival orders of the flow call `id`; none for a flow call that has none. */
export const ordersOf = (h: PipelineHost, id: string): ArrivalOrder[] => h.plan.flow_calls?.find((f) => f.id === id)?.arrivals ?? [];

/** One item: the task's chip, its emitted row or its result, and whether a resume chose anew from it; `place` numbers it. */
function arrivedItem(h: PipelineHost, order: ArrivalOrder, place: number) {
  const item = order.items[place]!;
  const task = h.links.byKey.get(item.key);
  const chip = taskChip(h.el, task ? kindUnit(task) : item.key, task ?? { key: item.key });
  const anew = place === order.chosen_anew ? html` <span class="anew" title=${chosenAnewTip()}>${chosenAnewText()}</span>` : nothing;
  return html`<li value=${place + 1}>${chip} <span>${arrivedItemText(item.row)}</span>${anew}</li>`;
}

/**
 * One arrival order's items, in order: the first `SHOWN`, then a count of the rest. The item a
 * resume chose anew from is always listed, in its place, with a count of the items around it.
 */
export function arrivedList(h: PipelineHost, order: ArrivalOrder) {
  const total = order.items.length;
  const anew = order.chosen_anew;
  const late = anew !== null && anew !== undefined && anew >= SHOWN && anew < total ? anew : null;
  const shown = Array.from({ length: Math.min(SHOWN, total) }, (_, at) => arrivedItem(h, order, at));
  const more = (n: number) => (n > 0 ? html`<li class="more">${moreArrived(n)}</li>` : nothing);
  const tail =
    late === null ? more(total - shown.length) : html`${more(late - SHOWN)}${arrivedItem(h, order, late)}${more(total - late - 1)}`;
  return html`<ol class="arrived" title=${arrivalOrderTip()}>${shown}${tail}</ol>`;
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
