// The toolbar's start (where the layer is, the pinned unit, the outline's control and
// "Show all inside"), and the lines above the canvas: a layer the run does not have, the
// forecast, the tasks no flow awaited.
import type { Forecast, Plan } from '@contraagent/api';
import { msg, str } from '@lit/localize';
import { forecastShown, notInPlan } from '../../../adapters/forecast.js';
import { forecastLine, forecastTip, notInPlanLine } from '../../../words/forecast.js';
import { html, nothing, type TemplateResult } from 'lit';
import { shortName } from '../../../adapters/graph/flow-index.js';
import { splitLayer } from '../../../adapters/graph/layer.js';
import { LOOP_SEGMENT } from '../../../adapters/graph/types.js';
import { where } from '../../../adapters/graph/words.js';
import { emit } from '../../../core/events.js';
import { kindUnit } from '../../../words/format.js';
import { unawaitedCount, unawaitedTip } from '../../../words/flow-calls.js';
import { taskChip } from '../../shared/task-chip.js';
import { go } from './actions.js';
import type { PipelineHost } from './host.js';

/** Which functions are drawn open: those the graph chooses, every one, or only those the reader opened. */
export type OpenMode = 'auto' | 'all' | 'none';

/** "Show all inside" and "Hide all inside": each sets its mode, and, pressed again, gives the choice back to the graph. */
export function openControls(mode: OpenMode, set: (m: OpenMode) => void): TemplateResult {
  const button = (m: OpenMode, label: string) =>
    html`<button type="button" aria-pressed=${mode === m} @click=${() => set(mode === m ? 'auto' : m)}>${label}</button>`;
  return html`<span class="opens">${button('all', msg('Show all inside'))}${button('none', msg('Hide all inside'))}</span>`;
}

/** The outline's control (`controls`: the outline's id): a box with a column at its start. */
export function outlineToggle(open: boolean, controls: string, toggle: () => void): TemplateResult {
  const word = open ? msg('Hide outline of the flow') : msg('Show outline of the flow');
  return html`<button type="button" class="otog" aria-expanded=${open} aria-controls=${controls} aria-label=${word} title=${word} @click=${toggle}>
    <svg width="14" height="14" viewBox="0 0 14 14" aria-hidden="true" focusable="false">
      <rect x="1.15" y="2.15" width="11.7" height="9.7" fill="none" stroke="currentColor" stroke-width="1.3"></rect>
      <path d="M5.15,2.15 V11.85" fill="none" stroke="currentColor" stroke-width="1.3"></path>
    </svg>
  </button>`;
}

/**
 * The toolbar's start: the outline's control (`toggle`), then where the layer is:
 * "Pipeline", then every level down to the one shown, auto-descended levels included; a
 * nested loop's box is a level below the box it is in; the pinned unit; `controls` (the
 * open controls) at its end. Nothing when it has nothing to show.
 */
export function crumbs(h: PipelineHost, toggle: TemplateResult | null, controls: TemplateResult | null) {
  const segs = h.segments;
  const pinned = h.unit;
  if (!segs.length && !pinned && !controls && !toggle) return nothing;
  const { path, loop } = splitLayer(segs);
  const levels = [
    ...path.map((fn, i) => ({ name: shortName(fn), tip: fn, to: path.slice(0, i + 1), loop: false })),
    // A loop by where it is: two loops one in the other are told apart.
    ...(loop ? loop.slice(LOOP_SEGMENT.length).split('.') : []).map((line, i, lines) => {
      const id = LOOP_SEGMENT + lines.slice(0, i + 1).join('.');
      const file = h.graph.boxes.find((b) => b.id === id)?.file || h.matrix?.box.file || '';
      const known = /^\d+$/.test(line);
      return {
        name: known ? msg(str`Loop at ${where(line, file)}`) : msg('Loop'),
        tip: known && file ? `${file}:${line}` : '',
        to: [...path, id],
        loop: true,
      };
    }),
  ];
  return html`<div class="tbar" slot="crumbs">
    ${toggle ?? nothing}
    ${
      segs.length
        ? html`<nav aria-label=${msg('Pipeline layer')}>
          <ol class="crumbs">
            <li><button type="button" class="top" @click=${() => go(h, [])}>${msg('Pipeline')}</button></li>
            ${levels.map((l, i) => {
              const last = i === levels.length - 1;
              return html`<li><span class="sep" aria-hidden="true">›</span>
                ${
                  last
                    ? html`<span aria-current="page" class=${l.loop ? '' : 'fn'} title=${l.tip || nothing}>${l.name}</span>`
                    : html`<button type="button" class=${l.loop ? '' : 'fn'} title=${l.tip || nothing} @click=${() => go(h, l.to)}>${l.name}</button>`
                }</li>`;
            })}
          </ol>
        </nav>`
        : nothing
    }
    ${
      pinned
        ? html`<span class="pin">${msg(str`Unit: ${pinned}`)}
          <button type="button" class="switch" @click=${() => emit(h.el, 'ca-navigate', { unit: '' })}>${msg('Clear highlight')}</button></span>`
        : nothing
    }
    ${controls ?? nothing}
  </div>`;
}

/** The layer the view route named that this run does not have. */
export function missingLine(missing: string) {
  if (!missing) return nothing;
  const segs = missing.split('/');
  const name = segs[segs.length - 1] || missing;
  return html`<div class="missing" role="status" title=${missing}>${msg(html`No layer <code>${name}</code> in this run`)}</div>`;
}

/** The tasks a top flow call created that no flow awaited (`FlowCallNode.unawaited`): a count and their names, each a chip that opens it. */
export function unawaitedLine(h: PipelineHost) {
  const keys = [...new Set((h.plan.flow_calls ?? []).filter((f) => f.parent === null).flatMap((f) => f.unawaited ?? []))];
  if (!keys.length) return nothing;
  return html`<div class="unawaited" title=${unawaitedTip()}>
    <span class="meta">${unawaitedCount(keys.length)}</span>
    ${keys.map((k) => {
      const n = h.links.byKey.get(k);
      return taskChip(h.el, n ? kindUnit(n) : k, n ?? { key: k });
    })}
  </div>`;
}

/** The forecast, when it expects tasks this run has not created: their count, time and cost, and the kinds not in the plan yet. */
export function forecastNote(plan: Plan, forecast: Forecast | null) {
  if (!forecastShown(forecast)) return nothing;
  const missing = notInPlanLine(notInPlan(forecast, plan));
  return html`<div class="forecast" title=${forecastTip(forecast)}><span class="expected-mark" aria-hidden="true"></span>${forecastLine(forecast)}${
    missing ? html`<span class="sep" aria-hidden="true">, </span>${missing}` : nothing
  }</div>`;
}
