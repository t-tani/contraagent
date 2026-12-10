// A layer's edges: the links of the tasks drawn in it, gathered onto the nodes they
// are drawn in. A task is given an earlier task's output (`given_from`), waits for it
// (`after`), or was created after its result (`created_from`); two nodes are joined
// once per type, and only by the strongest (`EDGE_TYPES`). A link from a task outside
// the layer is an incoming stub.
import { cmpPasses, loopsAt, nodeLabel, passesAt, placeOf, type FlowIndex, type FlowTask } from './flow-index.js';
import { EDGE_TYPES, type EdgeType, type GraphEdge, type GraphStub } from './types.js';

/** Where a task is drawn: its node, and the depth of the layer that node is in. */
export interface Drawn {
  node: string;
  depth: number;
}

/** A layer's edges and stubs, and the nodes whose tasks also wait for each other. */
export interface LayerLinks {
  edges: GraphEdge[];
  stubs: GraphStub[];
  inOrder: Set<string>;
}

/** The edge types stronger than `type`: one of them joining the same two leaves `type` undrawn. */
const stronger = (type: EdgeType): readonly EdgeType[] => EDGE_TYPES.slice(0, EDGE_TYPES.indexOf(type));

/** Two ends and a type, as one key. */
const endsKey = (from: string, to: string, type: EdgeType): string => `${from}\u0000${to}\u0000${type}`;

/** The earlier tasks `t` is joined to, each with how: given their outputs, waiting for them, created after their results. */
function earlierOf(t: FlowTask): [string, EdgeType][] {
  return [
    ...(t.n.given_from ?? []).map((k): [string, EdgeType] => [k, 'given']),
    ...(t.n.after ?? []).map((k): [string, EdgeType] => [k, 'after']),
    ...t.from.map((k): [string, EdgeType] => [k, 'created']),
  ];
}

/**
 * Whether `o` and `t` are in the same pass of every loop around both, in the deepest
 * layer both are drawn in (`od`, `td`: the depths of the layers they are drawn in).
 */
export function samePass(o: FlowTask, od: number, t: FlowTask, td: number): boolean {
  let d = 0;
  while (d < od && d < td && o.path[d] === t.path[d]) d++;
  const a = loopsAt(o, d);
  const b = loopsAt(t, d);
  let k = 0;
  while (k < a.length && a[k] === b[k]) k++;
  return cmpPasses(passesAt(o, d).slice(0, k), passesAt(t, d).slice(0, k)) === 0;
}

/** The stub of a task outside the layer `path`: the node it is in at the deepest layer that holds both. */
function stubOf(ix: FlowIndex, o: FlowTask, path: readonly string[]): { id: string; label: string } {
  let c = 0;
  while (c < path.length && o.path[c] === path[c]) c++;
  const p = placeOf(o, c);
  return { id: `stub:${c}:${p.id}`, label: nodeLabel(ix, p) };
}

/** The entry of `key`, made the first time. */
function entry<T>(m: Map<string, T>, key: string, make: () => T): T {
  const had = m.get(key);
  if (had) return had;
  const x = make();
  m.set(key, x);
  return x;
}

type Tally<T> = T & { tasks: Set<string> };

/**
 * The links of the tasks `inside` the layer `path`, on the nodes `drawn` has them in
 * (by key): an edge per two nodes and type, a stub per node outside and type (a task
 * not in `drawn`), each with the tasks it joins and only where no stronger type joins
 * the same two, in the order the tasks first made them.
 */
export function layerLinks(
  ix: FlowIndex,
  path: readonly string[],
  inside: readonly FlowTask[],
  drawn: ReadonlyMap<string, Drawn>,
): LayerLinks {
  const inOrder = new Set<string>();
  const pairs = new Map<string, Tally<{ from: string; to: string; type: EdgeType; samePass: boolean }>>();
  const stubs = new Map<string, Tally<{ id: string; label: string; to: string; type: EdgeType }>>();
  for (const t of inside) {
    const to = drawn.get(t.n.key) as Drawn;
    for (const [key, type] of earlierOf(t)) {
      const o = ix.byKey.get(key);
      if (!o) continue; // not in the plan yet
      const from = drawn.get(key);
      if (!from) {
        const s = stubOf(ix, o, path);
        entry(stubs, endsKey(s.id, to.node, type), () => ({ ...s, to: to.node, type, tasks: new Set() })).tasks.add(t.n.key);
      } else if (from.node === to.node) {
        if (type !== 'created') inOrder.add(to.node);
      } else {
        const e = entry(pairs, endsKey(from.node, to.node, type), () => ({
          from: from.node,
          to: to.node,
          type,
          tasks: new Set<string>(),
          samePass: false,
        }));
        e.tasks.add(t.n.key);
        if (samePass(o, from.depth, t, to.depth)) e.samePass = true;
      }
    }
  }
  const edges = [...pairs.values()]
    .filter((e) => !stronger(e.type).some((x) => pairs.has(endsKey(e.from, e.to, x))))
    .map((e) => ({ from: e.from, to: e.to, tasks: e.tasks.size, type: e.type, samePass: e.samePass, back: false }));
  const stubList = [...stubs.values()]
    .filter((s) => !stronger(s.type).some((x) => stubs.has(endsKey(s.id, s.to, x))))
    .map((s) => ({ id: s.id, label: s.label, to: s.to, tasks: s.tasks.size, type: s.type }));
  return { edges, stubs: stubList, inOrder };
}

/**
 * The edges and stubs in the order of their ends, not of the tasks that made them: the
 * same plan draws the same graph, whichever of its tasks ran first.
 */
export function byEnds(links: LayerLinks): LayerLinks {
  const order = (a: string, b: string): number => (a < b ? -1 : a > b ? 1 : 0);
  return {
    ...links,
    edges: [...links.edges].sort((x, y) => order(endsKey(x.from, x.to, x.type), endsKey(y.from, y.to, y.type))),
    stubs: [...links.stubs].sort((x, y) => order(endsKey(x.id, x.to, x.type), endsKey(y.id, y.to, y.type))),
  };
}
