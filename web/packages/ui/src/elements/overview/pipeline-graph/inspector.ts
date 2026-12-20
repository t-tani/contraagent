// The selection's card: what is selected, its facts and where it leads. The
// generic graph places it beside the item (its `inspector` slot). A fact whose value
// names itself ("failed", "5 of 6 tasks done", "up to 2 passes") takes the card's whole
// width; its label is for a screen reader.
import { isLaunched, spendOf, type TimeBoxRecord } from '@contraagent/api';
import { cycleIcon, innerIcon } from '@contraagent/elements/graph';
import { factLine, toneAttr } from '@contraagent/elements';
import { msg, str } from '@lit/localize';
import { html, nothing } from 'lit';
import { shortName } from '../../../adapters/graph/flow-index.js';
import { causeOf } from '../../../adapters/graph/input.js';
import type { Selected } from '../../../adapters/graph/selection.js';
import type { GraphNode, LayerMark } from '../../../adapters/graph/types.js';
import { doneOf, exceptions, executorWord, neighbours, notDone, stateWord, taskStateStyles, where } from '../../../adapters/graph/words.js';
import { executorIcon } from '../../../words/executor.js';
import { fmtDur, kindUnit, listText } from '../../../words/format.js';
import { costText, costTip } from '../../../words/cost.js';
import { passCount, passLabel, passSpread, passesRan, timeBoxFacts, timeBoxLabel, timeBoxLine, timeBoxTip } from '../../../words/index.js';
import { arrivalOrderLabel, stoppedAt, stoppedHere } from '../../../words/flow-calls.js';
import { arrivedList, ordersOf } from './arrivals.js';
import { taskChip } from '../../shared/task-chip.js';
import { primary, select, tasksOf } from './actions.js';
import type { PipelineHost } from './host.js';

/** A selection of one type: a loop box, a node or a mark. */
type Of<T extends Selected['type']> = Extract<Selected, { type: T }>;

/** The selection's card content, for the graph's `inspector` slot: its heading names the item, `[data-status]` its status. */
export function inspector(h: PipelineHost, s: Selected) {
  return html`<div slot="inspector" class="card">${card(h, s)}</div>`;
}

/** The card of each kind of item: a loop box, a function or kind node, a flow call's or a task's mark. */
function card(h: PipelineHost, s: Selected) {
  if (s.type === 'box') return boxCard(h, s);
  if (s.type === 'node') return s.node.type === 'flow' ? functionCard(h, s) : kindCard(h, s);
  return s.mark.flow ? flowCallCard(h, s, s.mark.flow) : taskCard(h, s);
}

/** A loop box: its passes, and how many units ran each number of passes when they differ. */
function boxCard(h: PipelineHost, s: Of<'box'>) {
  const b = s.box;
  const at = where(b.loop, b.file);
  return html`<h4 title=${b.file ? `${b.file}:${b.loop}` : nothing}>${cycleIcon(16)}${msg(str`Loop at ${at}`)}</h4>
    <dl>
      ${lead(msg('Passes'), passCount(b.passes))}
      ${b.spread.length > 1 ? row(msg('Units by number of passes'), passSpread(b.spread)) : nothing}
    </dl>
    ${actions(h, s, msg(str`Passes of the loop at ${at}`))}`;
}

/** A function node: its flow calls, its deadline, its tasks and the nodes around it. */
function functionCard(h: PipelineHost, s: Of<'node'>) {
  const n = s.node;
  return html`<h4 title=${n.name}>${innerIcon()}${n.label}</h4>
    <div class="sub">${msg('Function')}</div>
    <dl>
      ${row(msg('Flow calls'), n.calls)}
      ${n.timeBox ? row(msg('Deadline'), html`<span title=${timeBoxTip()}>${timeBoxFacts(n.timeBox)}</span>`) : nothing}
      ${nodeRows(h, n)}
    </dl>
    ${actions(h, s, msg(str`Inside ${n.label}`))}`;
}

/** A kind node: who runs its tasks, its kinds when more than one, its tasks and the nodes around it. */
function kindCard(h: PipelineHost, s: Of<'node'>) {
  const n = s.node;
  return html`<h4>${n.executor && n.executor !== 'mixed' ? executorIcon(n.executor === 'python') : nothing}${n.label}</h4>
    <div class="sub">${executorWord(n)}</div>
    <dl>
      ${n.kinds.length > 1 ? row(msg('Kinds'), listText(n.kinds)) : nothing}
      ${nodeRows(h, n)}
    </dl>
    ${actions(h, s, msg(str`Tasks of ${n.label}`))}`;
}

/** A node's tasks (done of all, then the others by state), the nodes it comes after and the nodes after it. */
function nodeRows(h: PipelineHost, n: GraphNode) {
  const { given, order, created, feeds } = neighbours(n, h.graph);
  const states = exceptions(n, h.live).map(([cls, t]) => html`<div class=${cls}>${t}</div>`);
  return html`${lead(msg('Tasks', { id: 'tasks', desc: 'A count of tasks' }), html`${doneOf(n.counts)}${states}`)}
    ${edgeRows(given, order, created)}
    ${row(msg('Later tasks'), namesOrNone(feeds))}`;
}

/** A flow call's mark: its status, its pass, the deadlines of its time boxes, its tasks, its error and where it stopped. */
function flowCallCard(h: PipelineHost, s: Of<'mark'>, flow: string) {
  const m = s.mark;
  const c = m.counts;
  return html`${markHead(h, s)}
    <dl>
      ${lead(msg('Status', { id: 'status', desc: 'The status of a task: done, failed, not started' }), status(h, m))}
      ${passRow(s)}
      ${c ? lead(msg('Tasks', { id: 'tasks', desc: 'A count of tasks' }), html`${doneOf(c)}${notDone(c, h.live).map((t) => html`<div>${t}</div>`)}`) : nothing}
      ${boxRows(m.timeBoxes ?? [])}
      ${m.error !== undefined ? row(msg('Error'), html`<span class="err">${m.error || msg('Flow call stopped with an error')}</span>`) : nothing}
      ${stopRow(h, m.key)}
      ${arrivalRows(h, m.key)}
    </dl>
    ${actions(h, s, msg(str`Inside ${shortName(flow)}`))}`;
}

/** A row per time box a flow call entered, in order: its deadline as an absolute time, its length, and its marks. */
function boxRows(boxes: readonly TimeBoxRecord[]) {
  return boxes.map(
    (b) => html`${row(timeBoxLabel(b, boxes.length), html`<span title=${timeBoxTip()}>${factLine(timeBoxLine(b))}</span>`)}`,
  );
}

/** A mark of one or more tasks: its status (and why it did not start), its pass, its attempts, their time and cost, and the flow calls its failure stopped. */
function taskCard(h: PipelineHost, s: Of<'mark'>) {
  const { node, mark: m } = s;
  const task = soleTask(h, m);
  const cause = m.state === 'blocked' ? causeOf(h)(m.key) : '';
  const keys = new Set(m.keys);
  const ran = h.journal.filter((r) => keys.has(r.key)).filter(isLaunched);
  const spend = spendOf(ran);
  const wall = ran.reduce((a, r) => a + (r.wall_s ?? 0), 0);
  return html`${markHead(h, s)}
    <dl>
      ${lead(msg('Status', { id: 'status', desc: 'The status of a task: done, failed, not started' }), cause ? html`${status(h, m)}<div class="cause">${cause}</div>` : status(h, m))}
      ${passRow(s)}
      ${m.count > 1 ? lead(msg('Tasks', { id: 'tasks', desc: 'A count of tasks' }), msg(str`${m.count} tasks`)) : nothing}
      ${row(msg('Attempts'), ran.length || msg('none', { id: 'none', desc: 'An empty value' }))}
      ${row(msg('Time'), ran.length ? fmtDur(wall) : msg('none', { id: 'none', desc: 'An empty value' }))}
      ${row(
        msg('Cost'),
        spend ? html`<span title=${costTip(spend.cost, spend.unknown) || nothing}>${costText(spend.cost, spend.unknown)}</span>` : '—',
      )}
      ${task ? stoppedRow(h, task.key) : nothing}
    </dl>
    ${actions(h, s, msg('Task detail'), node.kinds.length === 1 ? link(msg(str`Tasks of ${node.label}`), () => tasksOf(h, node)) : nothing)}`;
}

/** The one task a mark stands for; undefined for a flow call's mark and for a mark of several tasks. */
const soleTask = (h: PipelineHost, m: LayerMark) => (m.flow || m.count !== 1 ? undefined : h.links.byKey.get(m.key));

/** A mark's heading: its state's mark and its name (`kind · unit`), with its key, or its flow call, in the tooltip. */
function markHead(h: PipelineHost, { node, mark: m }: Of<'mark'>) {
  const name = kindUnit({ kind: soleTask(h, m)?.kind ?? node.label, unit: m.unit });
  const look = taskStateStyles(h.live)[m.state];
  return html`<h4 title=${m.flow ? msg(str`Flow call ${m.key}`) : m.key}><i class="mark" data-tone=${toneAttr(look?.tone)} data-shape=${look?.shape ?? nothing} aria-hidden="true"></i>${name}</h4>`;
}

/** A mark's state in words (`[data-status]`), in the text's colour: the mark in the heading carries the status. */
const status = (h: PipelineHost, m: LayerMark) => html`<span data-status>${stateWord(m.state, h.live)}</span>`;

/** The pass of a mark: its column's passes in a loop's passes, else how many passes its unit ran when more than 1. */
function passRow({ mark: m, passes }: Of<'mark'>) {
  if (passes.length) return lead(msg('Pass'), listText(passes.map(passLabel)));
  return m.passes ? lead(msg('Pass'), passesRan(m.passes)) : nothing;
}

/** One fact of the card: its label and its value. */
const row = (dt: string, dd: unknown) => html`<dt>${dt}</dt><dd>${dd}</dd>`;

/** A fact whose value names itself: across the card, its label for a screen reader. */
const lead = (dt: string, dd: unknown) => html`<dt class="sr">${dt}</dt><dd class="lead">${dd}</dd>`;

/** A list of names, "none" when it is empty. */
const namesOrNone = (xs: string[]) => (xs.length ? listText(xs) : msg('none', { id: 'none', desc: 'An empty value' }));

/** A button to where the selection leads; the primary one is where a double click or Enter goes. */
const link = (text: string, go: () => void, primary = false) =>
  html`<button type="button" class="go ${primary ? 'primary' : ''}" @click=${go}>${text}</button>`;

/** The card's buttons: where the selection leads first (`first`), any other (`more`), and "Clear selection". */
const actions = (h: PipelineHost, s: Selected, first: string, more: unknown = nothing) =>
  html`<div class="acts">${link(first, () => primary(h, s), true)}${more}<button type="button" class="switch" @click=${() => select(h, '')}>${msg('Clear selection')}</button></div>`;

/**
 * The nodes a node comes after, one row per lineage it has: given their output, run after
 * them (order only), created after their results; "Given output of: none" when it has none.
 */
function edgeRows(given: string[], order: string[], created: string[]) {
  const none = !given.length && !order.length && !created.length;
  return html`${given.length || none ? row(msg('Given output of'), namesOrNone(given)) : nothing}
    ${order.length ? row(msg('Runs after'), namesOrNone(order)) : nothing}
    ${created.length ? row(msg('Created after'), namesOrNone(created)) : nothing}`;
}

/** A flow call's mark that raised: where it stopped and the failed task it stopped for, which opens. */
function stopRow(h: PipelineHost, id: string) {
  const call = h.plan.flow_calls?.find((f) => f.id === id);
  if (!call || call.state !== 'raised') return nothing;
  const by = call.raised_by ? h.links.byKey.get(call.raised_by) : undefined;
  const name = by ? kindUnit(by) : (call.raised_by ?? '');
  const text = stoppedHere(call, name, h.run);
  if (!text) return nothing;
  return row(
    msg('Stopped', { id: 'flow-call-stopped', desc: 'Where a flow call stopped, and the failure that stopped it' }),
    html`<div>${text}</div>${
      call.raised_by ? html`<div class="down">${taskChip(h.el, name, by ?? { key: call.raised_by })}</div>` : nothing
    }`,
  );
}

/** A task's mark whose failure stopped flow calls (`raised_by`): each, with where it stopped. */
function stoppedRow(h: PipelineHost, key: string) {
  const calls = (h.plan.flow_calls ?? []).filter((f) => f.raised_by === key);
  if (!calls.length) return nothing;
  return row(
    msg('Stopped', { id: 'flow-call-stopped', desc: 'Where a flow call stopped, and the failure that stopped it' }),
    calls.map((f) => html`<div>${stoppedAt(f, h.run)}</div>`),
  );
}

/**
 * A flow call's arrival orders (`FlowCallNode.arrivals`): each its label, and under it the whole
 * width of the card for its items, in the order the flow call received them.
 */
function arrivalRows(h: PipelineHost, id: string) {
  const orders = ordersOf(h, id);
  return orders.map(
    (order) =>
      html`<dt class="wide">${arrivalOrderLabel(order.number, orders.length > 1)}</dt><dd class="wide">${arrivedList(h, order)}</dd>`,
  );
}
