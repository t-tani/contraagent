// The graph as a table, in its frame: a row per node.
import { html, nothing } from 'lit';
import { repeat } from 'lit/directives/repeat.js';
import { FRAME_MIN, FRAME_SHARE } from '../../core/frame.js';
import type { GraphHost } from '../host.js';
import { cycleIcon, innerIcon } from '../icons.js';
import type { EdgeStyle, GraphInput, GraphNode } from '../types.js';
import { notes } from './dag.js';

/** The names of the nodes `n` is joined to: by a solid edge, a dotted one or a dashed one, and the later ones. */
export function neighbours(
  n: GraphNode,
  g: Pick<GraphInput, 'edges' | 'stubs'>,
  nodes: ReadonlyMap<string, GraphNode>,
  inCluster: (label: string) => string,
): { solid: string[]; dotted: string[]; dashed: string[]; later: string[] } {
  const label = (id: string) => {
    const x = nodes.get(id);
    return !x ? id : x.cluster ? inCluster(x.label) : x.label;
  };
  const ix = indexOf(g);
  const stubs = ix.stubsTo.get(n.id) ?? [];
  const edges = ix.edgesTo.get(n.id) ?? [];
  const into = (style: EdgeStyle) => [
    ...stubs.filter((s) => s.style === style).map((s) => s.label),
    ...edges.filter((e) => e.style === style).map((e) => label(e.from)),
  ];
  return {
    solid: into('solid'),
    dotted: into('dotted'),
    dashed: into('dashed'),
    later: [...new Set((ix.edgesFrom.get(n.id) ?? []).map((e) => label(e.to)))],
  };
}

type Links = Pick<GraphInput, 'edges' | 'stubs'>;
type LinkIndex = {
  stubsTo: Map<string, Links['stubs'][number][]>;
  edgesTo: Map<string, Links['edges'][number][]>;
  edgesFrom: Map<string, Links['edges'][number][]>;
};

/** A graph's stubs and edges by the node they lead to, and its edges by the node they start at, in their order; once per graph. */
const indexes = new WeakMap<Links, LinkIndex>();
function indexOf(g: Links): LinkIndex {
  let ix = indexes.get(g);
  if (!ix) {
    const add = <T>(m: Map<string, T[]>, k: string, v: T) => (m.get(k) ?? m.set(k, []).get(k))?.push(v);
    ix = { stubsTo: new Map(), edgesTo: new Map(), edgesFrom: new Map() };
    for (const s of g.stubs) add(ix.stubsTo, s.to, s);
    for (const e of g.edges) {
      add(ix.edgesTo, e.to, e);
      add(ix.edgesFrom, e.from, e);
    }
    indexes.set(g, ix);
  }
  return ix;
}

/**
 * The graph as a table, in its frame: a row per node with its status (the node's
 * count and notes) and the nodes it is joined to. A row is selected as a node is,
 * with the same card.
 */
export function nodeTable(h: GraphHost) {
  const g = h.drawn;
  const w = h.words;
  const dotted = [...g.edges, ...g.stubs].some((e) => e.style === 'dotted');
  const dashed = [...g.edges, ...g.stubs].some((e) => e.style === 'dashed');
  const list = (xs: string[]) => w.list(xs) || w.none;
  // The frame keeps the drawing's height when the drawing of this graph was laid out (left to right); else the table's own, up to the frame's limit.
  const height =
    !h.down && h.laidOut && h.pz.frameH > 0
      ? `height:${Math.round(h.pz.frameH)}px`
      : `max-height:max(${FRAME_MIN}px, ${FRAME_SHARE * 100}vh)`;
  const rows = h.arr.drawn.map((id) => h.nodes.get(id)).filter((n): n is GraphNode => !!n);
  return html`<div class="frame tframe" part="frame" data-scroll="x" style=${height} @scroll=${() => h.card.place()}
      @click=${(e: MouseEvent) => !(e.target as Element).closest('tbody tr') && h.select(null)}>
    <table class="list view" part="table">
      <thead>
        <tr>
          <th scope="col" class="fit">${w.nameHeader}</th>
          <th scope="col" class="fit">${w.statusHeader}</th>
          <th scope="col">${w.solidHeader}</th>
          ${dotted ? html`<th scope="col">${w.dottedHeader}</th>` : nothing}
          ${dashed ? html`<th scope="col">${w.dashedHeader}</th>` : nothing}
          <th scope="col">${w.laterHeader}</th>
        </tr>
      </thead>
      <tbody>
        ${repeat(
          rows,
          (n) => n.id,
          (n) => {
            const nb = neighbours(n, g, h.nodes, w.inCluster);
            const box = n.cluster ? h.clusters.get(n.cluster) : undefined;
            const on = h.selected === n.id;
            const icons = html`${(n.icons ?? []).map((x) => h.renderIcon(x))}${n.drill ? html`<span class="tip-ic" title=${w.drill}>${innerIcon()}</span>` : nothing}`;
            return html`<tr class=${on ? 'sel' : ''} part="row" data-id=${n.id}
              @click=${(e: MouseEvent) => !(e.target as Element).closest('.loopchip') && e.detail < 2 && h.select(n.id)}
              @dblclick=${(e: MouseEvent) => !(e.target as Element).closest('.loopchip') && h.act(n.id)}>
            <th scope="row" class="fit">
              <span class="nm">${icons}<button type="button" class="name" title=${n.tip ?? nothing} aria-pressed=${on}
                @focus=${() => h.focusSelect(n.id)} @keydown=${(e: KeyboardEvent) => {
                  if (e.key !== 'Enter') return;
                  e.preventDefault();
                  h.act(n.id);
                }}>${n.label}</button>${
                  box?.drill
                    ? html`<button type="button" class="taskchip loopchip" title=${box.chipTip ?? nothing} aria-label=${box.chipLabel ?? nothing}
                    @click=${() => h.drill(box.id)}>${box.cycle ? html`<span class="tip-ic" title=${w.cycle}>${cycleIcon(12)}</span>` : nothing}${box.note ?? box.label}</button>`
                    : nothing
                }</span>
            </th>
            <td class="fit st">${statusLine(n)}</td>
            <td class="rel"><span>${list(nb.solid)}</span></td>
            ${dotted ? html`<td class="rel"><span>${list(nb.dotted)}</span></td>` : nothing}
            ${dashed ? html`<td class="rel"><span>${list(nb.dashed)}</span></td>` : nothing}
            <td class="rel"><span>${list(nb.later)}</span></td>
          </tr>`;
          },
        )}
      </tbody>
    </table>
  </div>`;
}

/** A node's status in one row, as its node in the graph says it: "28/30 | 1 failed | 1 not started". */
export function statusLine(n: GraphNode) {
  const sep = html`<span class="sep" aria-hidden="true"> | </span>`;
  return html`<span class="n" aria-hidden="true" title=${n.progress.label}>${n.progress.done}/${n.progress.total}</span><span class="sr">${n.progress.label}</span>${notes(
    n,
  ).map((x) => html`${sep}${x}`)}`;
}
