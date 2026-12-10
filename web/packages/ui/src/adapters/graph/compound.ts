// The pipeline graph as one drawing of several layers: the layer shown, with some of
// its functions drawn open, each a cluster that holds its own layer, recursively (a
// compound graph, laid out by `arrange` as a layered drawing of nested clusters).
//
// Which functions are open is a degree-of-interest choice (Furnas 1986, "Generalized
// fisheye views"; Card & Nation 2002, "Degree-of-interest trees"): each function node
// has an a-priori interest (its tasks, and whether any failed, runs or did not run,
// and whether the selection is in it) less its distance from the layer shown, and the
// most interesting open first while the drawing stays within a budget of nodes. The
// reader's own opens and closes outrank it.
//
// A function whose layer holds only it as a function (and kinds beside it) opens into
// the cluster of the function around it rather than into a cluster of its own, which
// is then named by the path of both ("topic_work › write_batches"): a chain of single
// calls is one box, as an editor's compact folders show a chain of single folders.
import { isPython, type Plan, type PlanNode } from '@contraagent/api';
import { failedCalls, indexOf, placeOf, push, startsWith, type FlowIndex, type FlowTask } from './flow-index.js';
import { arrange, extentOf } from '@contraagent/elements/graph';
import { layerLinks, type Drawn } from './links.js';
import { projectTasks, shapeOf } from './project.js';
import { noCounts } from './states.js';
import type { FlowBox, GraphNode, LayerMark, LayerModel, LoopBox, NodeCounts } from './types.js';

/** Between a function's place and the id of an item drawn inside it. */
export const IN_SEP = '::';
/** The prefix of a function drawn open: `fx::<place>`. */
export const FLOW_BOX = 'fx::';

/** Where a function node is, across every layer: its layer and its id there (`<layer>/<id>`). */
export const placeKey = (layer: readonly string[], id: string): string => `${layer.join('/')}/${id}`;

/** What a function's place holds, for choosing what to open. */
export interface PlaceStats {
  key: string;
  /** The layer it is in, and its node's id there. */
  layer: string[];
  id: string;
  name: string;
  /** Levels below the layer shown (0: a node of that layer). */
  depth: number;
  /** The loops of its layer's function around it, outermost first, and that function's file. */
  loops: number[];
  file: string;
  /** Its tasks by state. */
  counts: NodeCounts;
  tasks: number;
  /** Its agent tasks. */
  agent: number;
  failed: number;
  running: number;
  /** Tasks not done that will not run on their own: not started, and (once the run is over) pending. */
  stuck: number;
  /** A flow call in it stopped with an error. */
  errors: boolean;
  /** The ids of the nodes its own layer would draw. */
  kids: Set<string>;
  /** The places of the functions in its layer. */
  fns: Set<string>;
  /** The place it is in (null: a node of the layer shown). */
  parent: string | null;
}

export interface OpenChoice {
  /** Places the reader opened and closed: they outrank the choice. */
  open?: ReadonlySet<string>;
  closed?: ReadonlySet<string>;
  /** Open every function (bar `closed`). */
  all?: boolean;
  /** The most nodes the drawing holds before it stops opening functions on its own. */
  budget: number;
  /** Places of interest: the selection's, and those around it (`towardOf`); with `sel`, those of that selection. */
  toward?: ReadonlySet<string>;
  sel?: string;
  /** The run is live: a pending task is waiting, not stuck. */
  live?: boolean;
  /** The most layers the drawing may span (left to right, or top to bottom) before it closes again what it opened on its own. */
  maxSpan?: number;
}

/** The flow call `call` (dotted, `a.b.c`) or one around it (`a.b`, `a`) is in `raised`: one look per dot, not one per call raised. */
export function inRaised(call: string, raised: ReadonlySet<string>): boolean {
  if (!raised.size) return false;
  if (raised.has(call)) return true;
  for (let i = call.indexOf('.'); i >= 0; i = call.indexOf('.', i + 1)) if (raised.has(call.slice(0, i))) return true;
  return false;
}

/** A place of task `t`'s flow path, at depth `d`, before any task is counted in it: `depth` levels below the layer shown, in the place `parent`. */
function newPlace(t: FlowTask, d: number, depth: number, parent: string | null): PlaceStats {
  const p = placeOf(t, d);
  const layer = t.path.slice(0, d);
  return {
    key: placeKey(layer, p.id),
    layer,
    id: p.id,
    name: p.name,
    depth,
    loops: p.loops,
    file: d > 0 ? (t.frames[d - 1]?.file ?? '') : '',
    counts: noCounts(),
    tasks: 0,
    agent: 0,
    failed: 0,
    running: 0,
    stuck: 0,
    errors: false,
    kids: new Set(),
    fns: new Set(),
    parent,
  };
}

/** Counts task `n` in the place `s`: by state, as an agent's, and as failed, running or stuck (`live`: a pending task is waiting). */
function count(s: PlaceStats, n: PlanNode, live: boolean): void {
  const st = n.state;
  s.tasks += 1;
  s.counts.total += 1;
  s.counts[st] += 1;
  if (!isPython(n)) s.agent += 1;
  if (st === 'failed') s.failed += 1;
  else if (st === 'running') s.running += 1;
  else if (st === 'blocked' || (st === 'pending' && !live)) s.stuck += 1;
}

/** Every function place under the layer `focus`, with what it holds. */
export function placeStats(ix: FlowIndex, focus: readonly string[], live = false): Map<string, PlaceStats> {
  const out = new Map<string, PlaceStats>();
  const failed = failedCalls(ix);
  for (const t of ix.tasks) {
    if (!startsWith(t.path, focus)) continue;
    const errors = !!t.call && inRaised(t.call, failed);
    let parent: string | null = null;
    for (let d = focus.length; d < t.path.length; d++) {
      const key = placeKey(t.path.slice(0, d), placeOf(t, d).id);
      let s = out.get(key);
      if (!s) {
        s = newPlace(t, d, d - focus.length, parent);
        out.set(key, s);
      }
      count(s, t.n, live);
      if (errors) s.errors = true;
      const next = placeOf(t, d + 1);
      s.kids.add(next.id);
      if (next.type === 'flow') s.fns.add(placeKey(t.path.slice(0, d + 1), next.id));
      parent = key;
    }
  }
  return out;
}

/** A place's interest, before its distance: more tasks, and a failure, running work or a selection in it, more. */
export function interest(s: PlaceStats, toward: ReadonlySet<string> = new Set()): number {
  return Math.log2(1 + s.tasks) + (s.failed || s.errors ? 4 : 0) + (s.running ? 3 : 0) + (s.stuck ? 1.5 : 0) + (toward.has(s.key) ? 6 : 0);
}

/**
 * Whether a place is worth opening on its own: it holds agent tasks, a failure, running
 * work, work that will not run, or the selection. A place of finished Python steps says
 * all it has in its node's count. (Furnas's threshold: only what is interesting enough is shown.)
 */
export const notable = (s: PlaceStats, toward: ReadonlySet<string> = new Set()): boolean =>
  s.agent > 0 || s.failed > 0 || s.errors || s.running > 0 || s.stuck > 0 || toward.has(s.key);

/** Its degree of interest: its interest less its distance from the layer shown. */
export const doi = (s: PlaceStats, toward?: ReadonlySet<string>): number => interest(s, toward) - 1.5 * s.depth;

/** The item of `xs` with the highest score, the first of equals; undefined when there is none. */
function best<T>(xs: Iterable<T>, score: (x: T) => number): T | undefined {
  let top: T | undefined;
  let topScore = -Infinity;
  for (const x of xs) {
    const v = score(x);
    if (v > topScore) {
      top = x;
      topScore = v;
    }
  }
  return top;
}

/**
 * The places to draw open: the reader's own, then, while the drawing stays within
 * `budget` nodes, the rest in order of their degree of interest (a place's own
 * functions become candidates once it is open), those `notable` only. A place opens only
 * inside open places.
 */
export function chooseOpen(stats: ReadonlyMap<string, PlaceStats>, rootIds: number, c: OpenChoice): { open: Set<string>; auto: string[] } {
  const open = new Set<string>();
  const auto: string[] = [];
  const closed = c.closed ?? new Set<string>();
  const forced = c.open ?? new Set<string>();
  const score = (k: string): number => (forced.has(k) ? Infinity : doi(stats.get(k) as PlaceStats, c.toward));
  let visible = rootIds;
  const cands = new Set([...stats.values()].filter((s) => s.parent === null).map((s) => s.key));
  for (let k = best(cands, score); k !== undefined; k = best(cands, score)) {
    cands.delete(k);
    if (closed.has(k)) continue;
    const s = stats.get(k) as PlaceStats;
    const cost = s.kids.size - 1;
    const own = forced.has(k);
    const fits = visible + cost <= c.budget && notable(s, c.toward);
    if (!own && !c.all && !fits) continue;
    open.add(k);
    if (!own) auto.push(k);
    visible += cost;
    for (const f of s.fns) cands.add(f);
  }
  return { open, auto };
}

/** The places of interest for a selection: the place it is in or names, and every place around it. */
export function towardOf(sel: string, stats: ReadonlyMap<string, PlaceStats>): Set<string> {
  const out = new Set<string>();
  let key: string | null = null;
  if (sel.startsWith(FLOW_BOX)) key = sel.slice(FLOW_BOX.length).split('#')[0] ?? null;
  else if (sel.includes(IN_SEP)) key = sel.slice(0, sel.lastIndexOf(IN_SEP));
  for (let k = key; k !== null && stats.has(k); k = stats.get(k)?.parent ?? null) out.add(k);
  return out;
}

export interface Compound {
  model: LayerModel;
  /** The places drawn open. */
  open: Set<string>;
  stats: Map<string, PlaceStats>;
}

/**
 * The layer `focus` of the plan with the places `chooseOpen` picks drawn open: a node
 * per kind and per closed function, a cluster per open function (or one per chain of
 * single functions), the loop boxes of every layer drawn, and the edges between the
 * nodes the tasks are drawn in, whatever layer they are in.
 */
export function compound(plan: Plan, focus: readonly string[], choice: OpenChoice): Compound {
  const ix = indexOf(plan);
  const d0 = focus.length;
  const inside = ix.tasks.filter((t) => startsWith(t.path, focus));
  const stats = placeStats(ix, focus, choice.live);
  const rootIds = new Set(inside.map((t) => placeOf(t, d0).id)).size;
  const toward = choice.sel ? towardOf(choice.sel, stats) : choice.toward;
  const { open, auto } = chooseOpen(stats, rootIds, { ...choice, toward });
  let model = assemble(ix, focus, inside, stats, open);
  // Too long a drawing: close again what was opened last on its own (the least interesting,
  // and inside what was opened before it), until it spans `maxSpan` layers.
  const span = (m: LayerModel) => extentOf(arrange(shapeOf(m))).span;
  if (choice.maxSpan && !choice.all) {
    while (auto.length && span(model) > choice.maxSpan) {
      open.delete(auto.pop() as string);
      model = assemble(ix, focus, inside, stats, open);
    }
  }
  return { model, open, stats };
}

/** The id of item `id` of the layer drawn in the open place `k` ('': the layer shown). */
const prefix = (k: string, id: string): string => (k === '' ? id : `${k}${IN_SEP}${id}`);

/**
 * Where each task is drawn with the places `open` drawn open: in the innermost open place
 * on its flow path ('' for the layer shown, at depth `d0`), at that place's layer. And
 * each of those places' tasks: every task under it, those of the places open in it too.
 */
function containers(
  inside: readonly FlowTask[],
  d0: number,
  open: ReadonlySet<string>,
): { drawn: Map<string, Drawn>; tasks: Map<string, FlowTask[]> } {
  const drawn = new Map<string, Drawn>();
  const tasks = new Map<string, FlowTask[]>([['', []]]);
  for (const t of inside) {
    let d = d0;
    let key = '';
    tasks.get('')?.push(t);
    for (; d < t.path.length; d++) {
      const k = placeKey(t.path.slice(0, d), placeOf(t, d).id);
      if (!open.has(k)) break;
      key = k;
      push(tasks, k, t);
    }
    drawn.set(t.n.key, { node: prefix(key, placeOf(t, d).id), depth: d });
  }
  return { drawn, tasks };
}

/** The layer each container draws ('': the layer shown), as its own tasks project it. */
type Layers = ReadonlyMap<string, LayerModel>;

/** Place `s`'s node as the layer around it draws it closed. */
const closedNode = (s: PlaceStats, layers: Layers): GraphNode | undefined => layers.get(s.parent ?? '')?.nodes.find((n) => n.id === s.id);

/** Place `s` is drawn in the cluster of the place around it: that place's layer holds it as its only function, outside any loop box. */
function merges(s: PlaceStats, layers: Layers): boolean {
  if (s.parent === null) return false;
  const fns = layers.get(s.parent)?.nodes.filter((n) => n.type === 'flow') ?? [];
  return fns.length === 1 && fns[0]?.id === s.id && !fns[0]?.box;
}

/** The cluster an open place's content goes in: its own, or that of the place around it it merges into. */
function clusterOf(k: string, stats: ReadonlyMap<string, PlaceStats>, layers: Layers): string {
  const s = stats.get(k);
  return s && merges(s, layers) ? clusterOf(s.parent as string, stats, layers) : `${FLOW_BOX}${k}`;
}

/**
 * The functions drawn open, for the open places `keys` (outer ones first): a cluster
 * per place that does not merge into the one around it, drawn in its node's loop box or
 * in the cluster around it, with the parts of its chain.
 */
function flowBoxes(keys: readonly string[], stats: ReadonlyMap<string, PlaceStats>, layers: Layers): FlowBox[] {
  const fns = new Map<string, FlowBox>();
  for (const k of keys) {
    const s = stats.get(k) as PlaceStats;
    const own = closedNode(s, layers);
    const home = clusterOf(k, stats, layers);
    const node = own ? { ...own, id: prefix(s.parent ?? '', own.id) } : undefined;
    const part = { id: `${FLOW_BOX}${k}`, key: k, node: node as GraphNode };
    if (home !== part.id) {
      fns.get(home)?.parts.push(part);
      continue;
    }
    let parent: string | null = null;
    if (own?.box) parent = prefix(s.parent ?? '', own.box);
    else if (s.parent !== null) parent = clusterOf(s.parent, stats, layers);
    fns.set(home, { id: home, parent, parts: [part] });
  }
  return [...fns.values()];
}

/** A node's marks, one per unit of its own layer (`local`), as one per unit of the drawing (`units`). */
function inUnits(marks: readonly (LayerMark | null)[], local: readonly string[], units: readonly string[]): (LayerMark | null)[] {
  const by = new Map(local.map((u, i) => [u, marks[i] ?? null]));
  return units.map((u) => by.get(u) ?? null);
}

/** The layer `focus` with the places `open` drawn open (`compound`). */
function assemble(
  ix: FlowIndex,
  focus: readonly string[],
  inside: readonly FlowTask[],
  stats: ReadonlyMap<string, PlaceStats>,
  open: ReadonlySet<string>,
): LayerModel {
  const { drawn, tasks } = containers(inside, focus.length, open);
  const layers = new Map<string, LayerModel>();
  for (const [k, ts] of tasks) {
    const s = stats.get(k);
    layers.set(k, projectTasks(ix, s ? [...s.layer, s.name] : focus, ts).model);
  }
  // The layer shown first, then the open places, outer ones first.
  const depthOf = (k: string): number => (k === '' ? -1 : (stats.get(k)?.depth ?? 0));
  const keys = [...layers.keys()].sort((a, b) => depthOf(a) - depthOf(b));
  // Every node's marks in one unit order, the run's.
  const units = [...new Set([...layers.values()].flatMap((m) => m.units))].sort(
    (a, b) => (ix.unitRank.get(a) ?? 0) - (ix.unitRank.get(b) ?? 0),
  );
  // Edges between the nodes the tasks are drawn in; from outside the layer shown, stubs.
  const links = layerLinks(ix, focus, inside, drawn);

  const nodes: GraphNode[] = [];
  const boxes: LoopBox[] = [];
  for (const k of keys) {
    const m = layers.get(k) as LayerModel;
    const home = k === '' ? null : clusterOf(k, stats, layers);
    for (const b of m.boxes) boxes.push({ ...b, id: prefix(k, b.id), parent: b.parent ? prefix(k, b.parent) : home });
    for (const n of m.nodes) {
      if (n.type === 'flow' && open.has(placeKey(m.path, n.id))) continue;
      const id = prefix(k, n.id);
      const marks = n.units.length ? inUnits(n.units, m.units, units) : n.units;
      nodes.push({ ...n, id, box: n.box ? prefix(k, n.box) : home, units: marks, inOrder: links.inOrder.has(id) });
    }
  }
  const fns = flowBoxes(
    keys.filter((k) => k !== ''),
    stats,
    layers,
  );
  return { path: [...focus], nodes, boxes, fns, edges: links.edges, stubs: links.stubs, units };
}
