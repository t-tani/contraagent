// The layers of the run's flow: the graph of one, the one the graph opens on, and
// the layer a view route's segments name.
import type { Plan } from '@contraagent/api';
import { arrange, type GraphOrder } from '@contraagent/elements/graph';
import { failedCalls, indexOf, instanceOf, placeOf, shortName, startsWith, type FlowIndex, type FlowTask } from './flow-index.js';
import { arranged, project, shapeOf } from './project.js';
import { LOOP_SEGMENT, type LayerGraph } from './types.js';

/**
 * The layer `path` of the plan's flow. Pass the `order` of the last graph of this layer as
 * `prev` to keep its nodes in place; `down` lays out the edge paths for a drawing top to bottom
 * (a box's label is then on the side its edges come in).
 */
export function layerGraph(plan: Plan, path: readonly string[] = [], prev?: GraphOrder, down = false): LayerGraph {
  const { model } = project(plan, path);
  return arranged(model, arrange(shapeOf(model), prev, down));
}

/**
 * The layer the graph opens on: from the top, down while a layer has a single
 * node and it is a function's. It stops at a single function node whose flow call
 * raised or was closed, so a run that failed inside a flow opens on the node that
 * shows it, not inside it. A failed or not started task does not stop it: the layer
 * below shows that task's own mark. A static flow lands on its kinds.
 */
export function autoLayer(plan: Plan): string[] {
  const ix = indexOf(plan);
  const isSite = failureSites(ix);
  const path: string[] = [];
  for (;;) {
    const only = onlyFunction(ix, path);
    // Stop before entering a single function node that is itself a failure site.
    if (!only || only.tasks.some((t) => isSite(instanceOf(t, path.length, ix.calls).id))) return path;
    path.push(only.name);
  }
}

/**
 * Whether a flow call is a failure site: it raised or was closed, and no flow call inside
 * it did. A plan with no flow calls cannot tell its failure sites, and has none.
 */
function failureSites(ix: FlowIndex): (id: string) => boolean {
  const failed = failedCalls(ix);
  // The calls with a failed call inside them: every call a failed one's id starts with, and a dot.
  const around = new Set<string>();
  for (const r of failed) for (let i = r.indexOf('.'); i >= 0; i = r.indexOf('.', i + 1)) around.add(r.slice(0, i));
  return (id) => failed.has(id) && !around.has(id);
}

/** The layer `path`'s only node when it is a function's, with the tasks under it; null when the layer has another node, or none. */
function onlyFunction(ix: FlowIndex, path: readonly string[]): { name: string; tasks: FlowTask[] } | null {
  let only: { id: string; name: string } | null = null;
  const tasks: FlowTask[] = [];
  for (const t of ix.tasks) {
    if (!startsWith(t.path, path)) continue;
    const p = placeOf(t, path.length);
    if (p.type === 'kind' || (only && only.id !== p.id)) return null;
    only = p;
    tasks.push(t);
  }
  return only && { name: only.name, tasks };
}

/** A layer's segments: its path, and the loop box entered at its end (null when none). */
export function splitLayer(segments: readonly string[]): { path: string[]; loop: string | null } {
  const last = segments[segments.length - 1];
  return last?.startsWith(LOOP_SEGMENT) ? { path: segments.slice(0, -1), loop: last } : { path: [...segments], loop: null };
}

/**
 * The layer `segments` names, as the plan has it: the segments themselves when the
 * plan has that layer (a prefix of a task's flow path, and the loop box after it);
 * else, when the last function is named by its `module.qualname` (or, failing that,
 * its name) and the plan reaches it by one flow path only, that flow path, with the
 * loop box when the layer there has it. Null when the plan has no such layer.
 */
export function resolveLayer(plan: Plan, segments: readonly string[]): string[] | null {
  const { path, loop } = splitLayer(segments);
  const ix = indexOf(plan);
  const hasLoop = (p: readonly string[]) => !loop || project(plan, p).model.boxes.some((b) => b.id === loop);
  if (ix.tasks.some((t) => startsWith(t.path, path))) return hasLoop(path) ? [...segments] : null;
  const name = path[path.length - 1];
  if (name === undefined) return null;
  const found = (match: (fn: string) => boolean): string[][] => {
    const by = new Map<string, string[]>();
    for (const t of ix.tasks) t.path.forEach((fn, i) => match(fn) && by.set(t.path.slice(0, i + 1).join('/'), t.path.slice(0, i + 1)));
    return [...by.values()];
  };
  const exact = found((fn) => fn === name);
  const named = exact.length ? exact : found((fn) => shortName(fn) === name);
  const only = named.length === 1 ? (named[0] as string[]) : null;
  if (!only || !hasLoop(only)) return null;
  return loop ? [...only, loop] : only;
}

/** One level up from `segments`: null at the top (the layer the graph opens on, `auto`), [] for that layer. */
export function parentLayer(segments: readonly string[], auto: readonly string[]): string[] | null {
  if (segments.length <= auto.length) return null;
  const up = segments.slice(0, -1);
  return up.length <= auto.length ? [] : up;
}
