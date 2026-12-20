// What sits on the canvas around the view: the view switch at the toolbar's end, the
// legend and the zoom group over the frame's bottom corners, and the keys of the view
// shown under the canvas.
import { html, nothing, svg } from 'lit';
import { toneAttr } from '../../core/tone.js';
import { legend as legendRow, type LegendItem } from '../../primitives/legend.js';
import type { MarkMatrixInput } from '../../matrix/types.js';
import { slotsOf, type GraphHost } from '../host.js';

/**
 * The legend at the frame's bottom start corner, and (with `controls`, in the drawing)
 * the zoom group at its bottom end corner; nothing when neither has anything to show.
 */
export function hud(h: GraphHost, matrix: MarkMatrixInput | null, controls: boolean) {
  const items = legendItems(h, matrix);
  const zoom = controls && !matrix && !h.asTable;
  if (!items.length && !zoom) return nothing;
  return html`<div class="hud">
    ${items.length ? legendRow(items, { cls: 'big' }) : html`<span></span>`}
    ${zoom ? zoomTools(h) : nothing}
  </div>`;
}

/** The line of key hints under the canvas: it keeps its room, and shows its words while the graph has the focus. */
export function keys(h: GraphHost, matrix: MarkMatrixInput | null) {
  return html`<div class="keys" part="keys">${keyHints(h, matrix).map((k, i) => html`${i ? ', ' : ''}<span>${k}</span>`)}</div>`;
}

/** Zoom out, zoom in, and back to the whole drawing (which does nothing while the whole drawing shows at its own size). */
function zoomTools(h: GraphHost) {
  const pz = h.pz;
  const w = h.words;
  const whole = !pz.moved && pz.fitK >= 1;
  return html`<div class="tools">
    <button type="button" aria-label=${w.zoomOut} title=${w.zoomOutTip} @click=${() => pz.zoomBy(1 / 1.25)}>${zoomIcon('out')}</button>
    <button type="button" aria-label=${w.zoomIn} title=${w.zoomInTip} @click=${() => pz.zoomBy(1.25)}>${zoomIcon('in')}</button>
    <button type="button" title=${w.showAll} ?disabled=${whole} @click=${() => pz.showAll()}>${zoomIcon('all')}<span class="sr">${w.showAll}</span></button>
  </div>`;
}

/** The zoom group's icons: zoom out (a minus), zoom in (a plus), the whole drawing (four corners). */
const zoomIcon = (kind: keyof typeof ZOOM_PATHS) =>
  html`<svg class="ic" width="14" height="14" viewBox="0 0 14 14" aria-hidden="true" focusable="false">
    <path d=${ZOOM_PATHS[kind]} fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"></path>
  </svg>`;

const ZOOM_PATHS = {
  out: 'M3,7 H11',
  in: 'M3,7 H11 M7,3 V11',
  all: 'M1.7,5 V1.7 H5 M9,1.7 H12.3 V5 M12.3,9 V12.3 H9 M5,12.3 H1.7 V9',
} as const;

/** The two views, at the toolbar's end in each: the drawing, and the table (a mark matrix, or a row per node). */
export function viewSwitch(h: GraphHost, table: boolean) {
  const options = [
    { value: 'graph', label: h.words.graph },
    { value: 'table', label: h.words.table },
  ];
  return html`<cae-segmented class="views" .options=${options} .value=${table ? 'table' : 'graph'} label=${h.words.view}
    @cae-change=${(e: CustomEvent<{ value: string }>) => {
      e.stopPropagation();
      h.showView(e.detail.value === 'table' ? 'table' : 'graph');
    }}></cae-segmented>`;
}

/** The keys of the view shown. */
function keyHints(h: GraphHost, matrix: MarkMatrixInput | null): string[] {
  const w = h.words;
  const esc = h.selected ? w.clearKey : w.upKey;
  const keys = matrix ? w.matrixKeys : h.asTable ? w.tableKeys : w.graphKeys;
  return [...keys, esc].filter(Boolean);
}

/** A status mark in a state's look, as the legend shows it. */
const legendMark = (h: GraphHost, state: string) => {
  const look = h.states[state];
  return html`<span class="mark" data-tone=${toneAttr(look?.tone)} data-shape=${look?.shape ?? nothing}></span>`;
};

/** The states of the marks the view draws, in the matrix or in the nodes; none in the node table. */
function drawnStates(h: GraphHost, mx: MarkMatrixInput | null): string[] {
  if (mx) return mx.rows.flatMap((r) => r.cells.flatMap((m) => (m ? [m.state] : [])));
  if (h.asTable) return [];
  return h.drawn.nodes.flatMap((n) => slotsOf(n, h.drawn.series).flatMap((s) => (s ? [s.m.state] : [])));
}

/** The dashes of an edge's line in the legend, by its style. */
const DASHES = { solid: 'none', dotted: '0.1 4', dashed: '5 4' } as const;

/**
 * What the view shows that needs a word: the states of the marks shown, the icons the
 * host names, and the edge styles when another than solid is drawn. A badge, a cluster's
 * return and the mark of an item with an inner view name themselves in their tooltips.
 */
function legendItems(h: GraphHost, mx: MarkMatrixInput | null): LegendItem[] {
  const g = h.drawn;
  const flat = h.asTable && !mx;
  const present = new Set(drawnStates(h, mx));
  const styles = new Set(!mx && !flat ? [...g.edges, ...g.stubs].map((e) => e.style) : []);
  const edgeStyles =
    styles.size > 1 || (styles.size === 1 && !styles.has('solid'))
      ? (['solid', 'dotted', 'dashed'] as const).filter((s) => styles.has(s))
      : [];
  const icons = new Set(mx ? mx.head.flat().flatMap((c) => c.icons ?? []) : g.nodes.flatMap((n) => n.icons ?? []));
  const line = (style: 'solid' | 'dotted' | 'dashed') =>
    svg`<svg width="20" height="8" aria-hidden="true"><path class=${style} d="M1,4 H19" stroke-dasharray=${DASHES[style]}></path></svg>`;
  const edgeWord = { solid: h.words.solidEdge, dotted: h.words.dottedEdge, dashed: h.words.dashedEdge };
  return [
    ...Object.entries(h.states)
      .filter(([s]) => present.has(s))
      .map(([s, look]) => ({ label: look.label, icon: legendMark(h, s), decorative: true })),
    ...Object.entries(h.words.iconNames)
      .filter(([name]) => icons.has(name))
      .map(([name, label]) => ({ label, icon: h.renderIcon(name) })),
    ...edgeStyles.map((s) => ({ label: edgeWord[s], icon: line(s) })),
  ];
}
