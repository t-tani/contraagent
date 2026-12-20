// A layered graph: nodes in layers, joined by edges, in clusters; each node a
// group of marks, one per series. The views are in `views/`.
import { LitElement, adoptStyles, html, nothing, type CSSResult, type PropertyValueMap, type PropertyValues } from 'lit';
import { keyed } from 'lit/directives/keyed.js';
import { emit } from '../core/events.js';
import { withDefaults } from '../core/strings.js';
import type { CaeMarkMatrix } from '../matrix/mark-matrix.js';
import type { MarkMatrixInput, MarkMatrixStrings } from '../matrix/types.js';
import { legendStyles } from '../primitives/legend.js';
import { icon } from '../primitives/icon.js';
import type { StateStyles } from '../primitives/states.js';
import { base, markStyles } from '../styles/index.js';
import { arrange } from './arrange.js';
import { CardController } from './card.js';
import { slotsOf, type GraphHost } from './host.js';
import { layoutGraph, type GraphLayout, type Size } from './layout.js';
import { BAR_MARKS, fillNode } from './marks.js';
import { PanZoomController } from './pan-zoom.js';
import { DEFAULT_LAYERED_GRAPH_STRINGS, type LayeredGraphStrings } from './strings.js';
import { graphStyles } from './styles.js';
import type { Arrangement, DrawnGraph, GraphClusterInput, GraphInput, GraphNode, GraphOrder, LitMarks } from './types.js';
import { dag } from './views/dag.js';
import { hud, keys, viewSwitch } from './views/hud.js';
import { nodeTable } from './views/node-table.js';

/** Below this width, `direction: 'auto'` draws top to bottom, without zoom. */
export const NARROW = 640;

/** The space between what floats over the frame's bottom edge and the frame's edges. */
const HUD_GAP = 8;

/** The changes `willUpdate` reads: the properties, and the private `down`. */
type Changed = PropertyValues<CaeLayeredGraph> & PropertyValueMap<{ down: boolean }>;

const EMPTY: GraphInput = { series: [], nodes: [], clusters: [], edges: [], stubs: [] };

/** An arrangement's slots and the slots each edge passes, as one string: the same string, the same layout from the same sizes. */
const structures = new WeakMap<Arrangement, string>();
function structureOf(a: Arrangement): string {
  let s = structures.get(a);
  if (s === undefined) {
    s = JSON.stringify([a.slots, a.edgePaths.map((r) => r.steps.map((x) => x.id))]);
    structures.set(a, s);
  }
  return s;
}

/** Each mark by its id: the first of that id among the nodes' marks (each node's own, then its loose ones), then the matrix's. */
function marksById(drawn: DrawnGraph, matrix: MarkMatrixInput | null): Map<string, { drill?: boolean }> {
  const marks = new Map<string, { drill?: boolean }>();
  const add = (m: { id: string; drill?: boolean } | null): void => {
    if (m && !marks.has(m.id)) marks.set(m.id, m);
  };
  for (const n of drawn.nodes) {
    n.marks.forEach(add);
    n.loose.forEach(add);
  }
  for (const r of matrix?.rows ?? []) r.cells.forEach(add);
  return marks;
}

type LayKey = { key: string; structure: string; down: boolean; sizes: [string, number, number][] };

function sameLayKey(a: LayKey, b: LayKey | null): boolean {
  if (!b || a.key !== b.key || a.down !== b.down || a.structure !== b.structure || a.sizes.length !== b.sizes.length) return false;
  return a.sizes.every((x, i) => {
    const y = b.sizes[i] as [string, number, number];
    return x[0] === y[0] && x[1] === y[1] && x[2] === y[2];
  });
}

/**
 * A layered graph: each node in a layer by the longest path to it, edges bending only
 * in the gaps between layers and never passing a node or a cluster's label; a cluster
 * of nodes in a box (a cluster in a cluster: a box in a box), with, when it `cycle`s,
 * a dotted return from its last layer to its first; an edge from outside the graph
 * from a named stub. Inside each node, one mark per series id, at the same place in
 * every node, so a series can be followed across the graph; a mark is drawn in its
 * state's look (`states`). Above `barAt` marks, a node shows a bar of its counts and
 * lists its failed marks. The order depends on the structure only, and keeps a
 * previous `order`: nodes that appear later are added at the end of their layer.
 *
 * A click selects a mark, a node or a cluster (`cae-select`); a card beside it (the
 * host's content, in the `inspector` slot) moves with it as the graph pans and zooms,
 * and hides while it is out of the frame; on a narrow screen it is a sheet under the
 * frame. A double click or Enter is the item's action (`cae-activate`), or opens its
 * inner view (`cae-drill`, for an item with `drill`). Hovering or focusing a mark
 * highlights its series and what `related` names. The frame first shows the whole
 * graph; Ctrl (or ⌘) and the wheel, or the buttons, zoom; dragging pans; "Show all"
 * goes back. "Graph | Table" changes the view (`cae-view-change`): the table is a row
 * per node, with its status and the nodes it is joined to. With `matrix`, the frame
 * shows that `<cae-mark-matrix>` as the table instead. With `controls` false, the
 * buttons and "Graph | Table" are not drawn.
 *
 * Look: one panel, the canvas. A toolbar along its top edge holds the `crumbs` slot at
 * its start and "Graph | Table" at its end; the `aside` slot is a column at the frame's
 * start (above it on a narrow screen); the legend and the zoom buttons float over the
 * frame's bottom corners, and the whole drawing keeps clear of them. The drawing lies
 * on a grid of fine crosses that pans and zooms with it. A node is a block of two
 * compartments: its header on a band of its own, its marks under it.
 *
 * Size: the element is as wide as its container. Without a height set on it, the
 * frame is as tall as the whole drawing at that width (never scaled up), up to 70% of
 * the window's height or 360 px, whichever is more, and taller when the card or the
 * `aside` column needs it; top to bottom, as tall as the drawing. A height set on the
 * element (or given it by a flex or grid container) is shared: the toolbar and the line
 * of key hints keep theirs, and the frame takes the rest, the drawing fitted in it.
 *
 * Keyboard: Tab moves between nodes; the arrow keys, Home and End move between a
 * node's marks, and a mark out of the frame is brought into it; Shift and an arrow
 * key move along an edge to an earlier or a later node, on the same series; what has
 * the focus is selected (Tab goes on to the card); Enter is the item's action; Escape
 * clears the selection (and, with none, is left to the host).
 *
 * @tagname cae-layered-graph
 * @fires cae-select - `{id}`: a mark, a node, a cluster or a table row was selected; `{id: null}`: the selection was cleared
 * @fires cae-activate - `{id}`: an item's action (a double click or Enter)
 * @fires cae-drill - `{id}`: an item's inner view (a double click or Enter on an item with `drill`, a cluster's chip in the table, a later part of a cluster's `path`)
 * @fires cae-toggle - `{id, open}`: an item's open or close control (`toggle`) was used
 * @fires cae-view-change - `{view}`: "Graph" or "Table" was chosen
 * @slot inspector - the selected item's card: its first heading and its `[data-status]` name it to a screen reader
 * @slot crumbs - the toolbar's start, before "Graph | Table" (where the graph is, the host's own controls)
 * @slot aside - a column at the frame's start, as tall as the frame (an outline of the graph); above the frame on a narrow screen
 * @csspart frame - the frame every view is drawn in
 * @csspart stage - what pans and zooms
 * @csspart node - each node
 * @csspart node-header - a node's header: its icons, its name and its count
 * @csspart node-name - a node's name
 * @csspart node-body - the compartment under a node's header: its marks, the items expected and its notes
 * @csspart mark - each mark
 * @csspart cluster - each cluster
 * @csspart cluster-label - a cluster's header
 * @csspart edge - each edge
 * @csspart stub - each stub
 * @csspart legend - the legend
 * @csspart toolbar - the line along the canvas's top edge
 * @csspart keys - the line of key hints under the canvas
 * @csspart inspector - the selected item's card
 * @csspart table - the node table
 * @csspart row - each row of the node table
 */
export class CaeLayeredGraph extends LitElement {
  static override styles = [base, markStyles, legendStyles, graphStyles];
  static override properties = {
    graph: { attribute: false },
    states: { attribute: false },
    selected: { attribute: false },
    highlight: { attribute: false },
    order: { attribute: false },
    key: {},
    direction: {},
    view: {},
    matrix: { attribute: false },
    barAt: { type: Number },
    controls: { type: Boolean },
    related: { attribute: false },
    strings: { attribute: false },
    matrixStrings: { attribute: false },
    renderIcon: { attribute: false },
    iconStyles: { attribute: false },
    hover: { state: true },
    down: { state: true },
    lay: { state: true },
    announced: { state: true },
    crumbed: { state: true },
    sided: { state: true },
  };

  graph: GraphInput = EMPTY;
  states: StateStyles = {};
  /** The selected item's id (a mark's, a node's or a cluster's), or null. */
  selected: string | null = null;
  /** The series highlighted while no mark is hovered, focused or selected. */
  highlight: string | null = null;
  /** The order of an earlier drawing of this graph (`arrange(...).order`): its items stay where they are. */
  order: GraphOrder | undefined = undefined;
  /** The graph's identity: a new key is a new graph (the frame shows all of it again); the same key while the graph changes keeps the zoom and pan. */
  key = '';
  /** Left to right, top to bottom, or by the width (`auto`: top to bottom below `NARROW` px). */
  direction: 'auto' | 'across' | 'down' = 'auto';
  /** The node table instead of the drawing. */
  view: 'graph' | 'table' = 'graph';
  /** The zoom buttons and "Graph | Table" under the frame; false for a graph that is only shown (the wheel with Ctrl or ⌘, and dragging, still zoom and pan). */
  controls = true;
  /** A mark matrix shown in the frame as the table, or null. */
  matrix: MarkMatrixInput | null = null;
  /** Above this many marks, a node shows a bar of its counts. */
  barAt = BAR_MARKS;
  /**
   * The marks a hovered or selected series (or a mark's id, outside any series) lights; default: its own.
   * A map gives each the style of the link that joins it to the series, drawn as a ring in that style.
   */
  related: ((key: string) => LitMarks) | undefined = undefined;
  strings: Partial<LayeredGraphStrings> = {};
  matrixStrings: Partial<MarkMatrixStrings> = {};
  /** Draws an icon of a node, a matrix header and the legend; default: `icon(name)`. */
  renderIcon: (name: string) => unknown = (name) => icon(name);
  /** Styles for what `renderIcon` draws, added to the element's own. */
  iconStyles: readonly CSSResult[] = [];

  /** The series (or a mark's id) under the pointer or focus. */
  private hover: string | null = null;
  /** Top to bottom. */
  private down = false;
  /** Where everything is drawn, from the sizes measured after the last render. */
  private lay: GraphLayout | null = null;
  /** What the live region says: the item just selected, and its status. */
  private announced = '';
  /** The host fills the `crumbs` slot, and the `aside` slot. */
  private crumbed = false;
  private sided = false;
  /** The band at the frame's bottom that the legend and the zoom buttons float over: their height and the gaps around them. */
  private band = 0;
  private asideSize?: ResizeObserver;

  private arr: Arrangement = arrange(EMPTY);
  private words: LayeredGraphStrings = DEFAULT_LAYERED_GRAPH_STRINGS;
  /** The graph, its nodes with their defaults. */
  private drawn: DrawnGraph = { ...EMPTY, nodes: [] };
  private nodes = new Map<string, GraphNode>();
  private clusters = new Map<string, GraphClusterInput>();
  /** Each mark's series ('' outside any series), by its id. */
  private markSeries = new Map<string, string>();
  /** Each group's focused mark (roving tabindex): one tab stop per group. */
  private readonly active = new Map<string, number>();
  /** What the sizes were last measured for, what the layout was computed from, and the graph it is of. */
  private measured: { graph: GraphInput; key: string } | null = null;
  /** What the layout was computed from: the graph's key, its structure (`structureOf`), the direction and the sizes. */
  private layKey: LayKey | null = null;
  private layFor: string | null = null;
  private litCache: { key: string | null; graph: GraphInput; related: unknown; on: LitMarks | null } | null = null;
  private scrolled: Element | null = null;
  /** The marks by id, for the graph and the matrix they were found in (`findMark`). */
  private markIx: { drawn: DrawnGraph; matrix: MarkMatrixInput | null; marks: Map<string, { drill?: boolean }> } | null = null;

  private readonly pz = new PanZoomController(this, {
    frame: () => this.renderRoot.querySelector<HTMLElement>('.frame'),
    stage: () => this.renderRoot.querySelector<HTMLElement>('.stage'),
    grid: () => this.renderRoot.querySelector('.grid pattern'),
    drawing: () =>
      this.lay && !this.matrix
        ? { w: this.lay.w, h: this.lay.h, down: this.down, room: this.card.room, beside: this.asideHeight(), below: this.band }
        : null,
    wheel: () => this.view !== 'table' && !this.matrix,
    down: () => this.down,
    onMove: () => this.card.place(),
    onResize: () => {
      this.measureBand();
      this.fit();
      this.card.place();
    },
  });

  private readonly card: CardController = new CardController(this, {
    docked: () => this.down,
    frameH: () => this.pz.frameH,
    // A mark matrix: the frame's least height holds the card.
    grow: () => (this.matrix ? this.requestUpdate() : this.fit()),
    pressed: () => this.pz.pressed,
    inner: () => this.matrixEl()?.renderRoot ?? null,
  });

  /** This element as its views see it (`host.ts`), its private members included. */
  private readonly h = this as unknown as GraphHost;

  private matrixEl(): CaeMarkMatrix | null {
    return this.renderRoot.querySelector<CaeMarkMatrix>('cae-mark-matrix');
  }

  protected override willUpdate(changed: Changed): void {
    if (changed.has('key') && changed.get('key') !== undefined) {
      this.pz.reset();
      this.active.clear();
    }
    if (changed.has('strings')) this.words = withDefaults(DEFAULT_LAYERED_GRAPH_STRINGS, this.strings);
    if (changed.has('direction') && this.direction !== 'auto') this.down = this.direction === 'down';
    if (changed.has('graph') || changed.has('order') || changed.has('down') || changed.has('direction')) {
      this.arr = arrange(this.graph, this.order, this.down);
      this.clusters = new Map(this.graph.clusters.map((c) => [c.id, c]));
    }
    if (changed.has('graph') || changed.has('states') || changed.has('strings')) {
      const g = this.graph;
      this.drawn = { ...g, nodes: g.nodes.map((n) => fillNode(n, this.states, this.words.progress)) };
      this.nodes = new Map(this.drawn.nodes.map((n) => [n.id, n]));
      this.markSeries = new Map(
        this.drawn.nodes.flatMap((n) => slotsOf(n, g.series).flatMap((s) => (s ? [[s.m.id, s.series] as const] : []))),
      );
    }
  }

  override connectedCallback(): void {
    super.connectedCallback();
    this.addEventListener('keydown', this.onEscape);
  }

  override disconnectedCallback(): void {
    super.disconnectedCallback();
    this.removeEventListener('keydown', this.onEscape);
    this.asideSize?.disconnect();
    this.asideSize = undefined;
  }

  protected override updated(changed: PropertyValues<this>): void {
    if (changed.has('iconStyles') && this.renderRoot instanceof ShadowRoot)
      adoptStyles(this.renderRoot, [...(this.constructor as typeof LitElement).elementStyles, ...this.iconStyles]);
    const mx = this.matrixEl();
    if (mx && mx !== this.scrolled) {
      // A scroll inside the matrix moves the selected mark: the card follows it.
      this.scrolled = mx;
      mx.renderRoot.addEventListener('scroll', () => this.card.place(), { capture: true });
    }
    this.measureBand();
    this.place();
    this.card.place();
    if (changed.has('selected')) this.selectionChanged();
  }

  /** Put the focus on an item's open or close control (`toggle`), else on the item: where it was after the item was drawn again. */
  focusToggle(id: string, tries = 4): void {
    const root = this.renderRoot;
    // A drawing of a new structure is first drawn hidden, to be measured: focus it once it is placed.
    if (root.querySelector('.dag.unplaced') && tries > 0) {
      void this.updateComplete.then(() => requestAnimationFrame(() => this.focusToggle(id, tries - 1)));
      return;
    }
    const sel = this.clusters.has(id)
      ? `.cluster[data-cluster="${CSS.escape(id)}"] > .cue .tog`
      : `.node[data-id="${CSS.escape(id)}"] .tog`;
    const el = root.querySelector<HTMLElement>(sel);
    if (el) this.card.focusQuietly(el);
    else this.focusItem(id);
  }

  /**
   * Put the focus on an item without selecting it: a node (its focused mark, else its
   * name) or a cluster (its name); with null, or when it is not drawn, on the first
   * thing to focus (in the `crumbs` slot, a navigation's first, else the first node).
   */
  focusItem(id: string | null): void {
    const root = this.renderRoot;
    let el: HTMLElement | null = null;
    if (id && this.clusters.has(id)) el = root.querySelector<HTMLElement>(`.cluster[data-cluster="${CSS.escape(id)}"] > .hd .name`);
    else if (id) el = root.querySelector<HTMLElement>(`.node[data-id="${CSS.escape(id)}"] [tabindex="0"]`);
    const crumbs = root.querySelector<HTMLSlotElement>('slot[name="crumbs"]')?.assignedElements({ flatten: true }) ?? [];
    const inCrumbs = (sel: string) =>
      crumbs.map((c) => (c.matches(sel) ? (c as HTMLElement) : c.querySelector<HTMLElement>(sel))).find(Boolean);
    const first = () =>
      inCrumbs('nav button') ??
      inCrumbs('button') ??
      root.querySelector<HTMLElement>('.mark[tabindex="0"], .node .name') ??
      this.matrixEl()?.renderRoot.querySelector<HTMLElement>('.mark[tabindex="0"]') ??
      null;
    this.card.focusQuietly(el ?? first());
  }

  /** After a new selection: the card describes the item, the live region names it, and on a narrow screen the item is scrolled into view. */
  private selectionChanged(): void {
    const [name, status] = this.card.describe();
    const said = name ? [name, status].filter(Boolean).join(', ') : '';
    if (said !== this.announced) this.announced = said;
    if (this.down) this.card.whenReleased(() => this.card.revealOverSheet());
  }

  /** Measure what was drawn when the graph or the width changed; lay it out again when the structure or a size changed. */
  private place(): void {
    const dagEl = this.renderRoot.querySelector<HTMLElement>('.dag');
    if (!dagEl) return;
    const g = this.graph;
    const seen = `${this.down}|${this.clientWidth}`;
    if (this.measured?.graph === g && this.measured.key === seen) return this.fit();
    this.measured = { graph: g, key: seen };
    const sizes = new Map<string, Size>();
    for (const el of dagEl.querySelectorAll<HTMLElement>('[data-id]'))
      sizes.set(el.dataset['id'] ?? '', { w: el.offsetWidth, h: el.offsetHeight });
    const a = this.arr;
    const key = {
      key: this.key,
      structure: structureOf(a),
      down: this.down,
      sizes: [...sizes].map(([id, s]): [string, number, number] => [id, s.w, s.h]),
    };
    if (sameLayKey(key, this.layKey)) return this.fit();
    this.layKey = key;
    this.layFor = this.key;
    this.lay = layoutGraph(a, sizes, this.down);
    void this.updateComplete.then(() => this.fit());
  }

  /** Top to bottom on a narrow screen (`auto`); otherwise the whole graph in a frame, until the reader zooms or pans. */
  private fit(): void {
    if (this.direction === 'auto') {
      const w = this.clientWidth;
      const down = w > 0 && w < NARROW;
      if (down !== this.down) this.down = down;
    }
    this.pz.fit();
  }

  private readonly onEscape = (e: KeyboardEvent): void => {
    if (e.key !== 'Escape' || e.defaultPrevented || !this.selected) return;
    e.preventDefault();
    this.select(null);
  };

  private select(id: string | null): void {
    if (id !== this.selected) emit(this, 'cae-select', { id });
  }

  /** An item's action: its inner view when it has one. */
  protected act(id: string): void {
    const x = this.nodes.get(id) ?? this.clusters.get(id) ?? this.findMark(id);
    if (x?.drill) this.drill(id);
    else if (x) emit(this, 'cae-activate', { id });
  }

  private findMark(id: string): { drill?: boolean } | null {
    let ix = this.markIx;
    if (ix?.drawn !== this.drawn || ix.matrix !== this.matrix) {
      ix = { drawn: this.drawn, matrix: this.matrix, marks: marksById(this.drawn, this.matrix) };
      this.markIx = ix;
    }
    return ix.marks.get(id) ?? null;
  }

  /** The series (or mark id) highlighted: the one hovered or focused, else the selected mark's, else `highlight`; and the marks it lights. */
  protected lit(): { key: string | null; on: LitMarks | null } {
    const sel = this.selected;
    const mine = this.hover === null && sel !== null && this.markSeries.has(sel) ? this.markSeries.get(sel) || sel : null;
    const key = this.hover ?? mine ?? this.highlight ?? null;
    const c = this.litCache;
    if (c && c.key === key && c.graph === this.graph && c.related === this.related) return c;
    const on = key === null ? null : (this.related ?? ((k: string) => new Set([k])))(key);
    this.litCache = { key, graph: this.graph, related: this.related, on };
    return this.litCache;
  }

  private known(id: string): boolean {
    return this.nodes.has(id) || this.clusters.has(id) || !!this.findMark(id);
  }

  override render() {
    const h = this.h;
    const mx = this.matrix;
    const body = mx ? this.matrixView(mx) : this.view === 'table' ? nodeTable(h) : dag(h);
    const bar = this.crumbed || this.controls;
    return html`<div class="col">
      <div class="canvas">
        <div class="bar ${bar ? '' : 'none'}" part="toolbar">
          <slot name="crumbs" @slotchange=${this.onCrumbs}></slot>
          ${this.controls ? viewSwitch(h, !!mx || this.view === 'table') : nothing}
        </div>
        <div class="body">
          <div class="side ${this.sided ? '' : 'none'}"><slot name="aside" @slotchange=${this.onAside}></slot></div>
          <div class="main">${body}${hud(h, mx, this.controls)}${this.down ? nothing : this.inspector()}<div class="sr" role="status">${this.announced}</div></div>
        </div>
        ${this.down ? this.inspector() : nothing}
      </div>
      ${keys(h, mx)}
    </div>`;
  }

  private readonly onCrumbs = (e: Event): void => {
    this.crumbed = (e.target as HTMLSlotElement).assignedElements().length > 0;
  };

  /** The `aside` slot's content: the frame grows to its height, and fits again when it changes. */
  private readonly onAside = (e: Event): void => {
    const els = (e.target as HTMLSlotElement).assignedElements();
    this.sided = els.length > 0;
    this.asideSize?.disconnect();
    if (!els.length) return;
    this.asideSize ??= new ResizeObserver(() => this.fit());
    for (const el of els) this.asideSize.observe(el);
  };

  /** The height of the `aside` slot's content beside the frame (none above it, on a narrow screen). */
  private asideHeight(): number {
    if (!this.sided || this.clientWidth < NARROW) return 0;
    const els = this.renderRoot.querySelector<HTMLSlotElement>('slot[name="aside"]')?.assignedElements() ?? [];
    return Math.max(0, ...els.map((el) => el.scrollHeight));
  }

  /** The band the legend and the zoom buttons float over: written on the frame's box (`--hud`) for the views that scroll under it. */
  private measureBand(): void {
    const hudEl = this.renderRoot.querySelector<HTMLElement>('.hud');
    const band = hudEl?.offsetHeight ? hudEl.offsetHeight + 2 * HUD_GAP : 0;
    if (band === this.band) return;
    this.band = band;
    this.renderRoot.querySelector<HTMLElement>('.main')?.style.setProperty('--hud', `${band}px`);
  }

  /** The selected item's card, around the `inspector` slot: when the host fills the slot and the item is drawn. */
  private inspector() {
    const sel = this.selected;
    if (!sel || !this.querySelector('[slot=inspector]') || !this.known(sel)) return nothing;
    return keyed(
      sel,
      html`<section id="insp" class="insp ${this.down ? 'sheet' : ''}" part="inspector" aria-label=${this.words.inspector} @keydown=${this.card.onCardKey}>
        <span class="ptr" aria-hidden="true"></span>
        <div class="scroll"><slot name="inspector"></slot></div>
      </section>`,
    );
  }

  /** A mark matrix in the frame, at least as tall as the drawing was (and as the card needs), centred in it. */
  private matrixView(mx: MarkMatrixInput) {
    const least = this.down ? 0 : Math.round(Math.max(this.pz.frameH, this.card.room));
    return html`<div class="frame mxframe" part="frame" style=${least ? `min-height:${least}px` : ''}>
      <cae-mark-matrix .matrix=${mx} .states=${this.states} .selected=${this.selected} .highlight=${this.highlight} .key=${this.key}
        .strings=${this.matrixStrings} .renderIcon=${this.renderIcon} .iconStyles=${this.iconStyles}></cae-mark-matrix>
    </div>`;
  }

  // What the views read and call besides the members above (`host.ts`).
  protected get laidOut(): boolean {
    return this.layFor === this.key;
  }

  protected get asTable(): boolean {
    return this.view === 'table';
  }

  protected focusSelect(id: string): void {
    if (!this.card.quiet) this.select(id);
  }

  protected drill(id: string): void {
    emit(this, 'cae-drill', { id });
  }

  protected toggle(id: string, open: boolean): void {
    emit(this, 'cae-toggle', { id, open });
  }

  protected showView(v: 'graph' | 'table'): void {
    // A mark matrix is the table: only "Graph" leaves it, and the host decides where to.
    if (this.matrix && v === 'table') return;
    if (!this.matrix) this.view = v;
    emit(this, 'cae-view-change', { view: v });
  }
}

declare global {
  interface HTMLElementTagNameMap {
    'cae-layered-graph': CaeLayeredGraph;
  }
}
