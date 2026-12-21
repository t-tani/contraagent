// The task pane: a task open beside the view of a run's tab, and the bar above
// a task's view (beside a view or on its own) that steps to the task before or
// after it, to the next problem, widens it to the whole view or puts it back,
// and closes it.
import { filterJournal, filterTasks, sortTasks } from '../../adapters/filters.js';
import type { JournalRow, Outcome, RunDerived, TaskRow } from '@contraagent/api';
import { msg, str } from '@lit/localize';
import { css, html, nothing, svg, type TemplateResult } from 'lit';
import type { ViewRoute } from '../../core/view-route.js';

/** The outcomes the next problem steps through: what the overview lists as problems, and a task that waits for an answer. */
const PROBLEMS: ReadonlySet<Outcome> = new Set<Outcome>(['failed', 'partial', 'asked', 'not_started']);

/** The tasks of `rows` under their kinds, each kind where its first task is: the timeline's order. */
function byKind(rows: readonly TaskRow[]): TaskRow[] {
  const kinds = new Map<string, TaskRow[]>();
  for (const t of rows) {
    const list = kinds.get(t.kind);
    if (list) list.push(t);
    else kinds.set(t.kind, [t]);
  }
  return [...kinds.values()].flat();
}

/**
 * The tasks in the order the view beside the task pane lists them, which the previous and
 * next task follow: the tasks table's rows as filtered and sorted, the history's tasks by
 * their latest attempt shown, else the timeline's order (each kind's tasks under it).
 */
export function taskOrder(route: ViewRoute, d: RunDerived, journal: readonly JournalRow[], q: string): string[] {
  switch (route.tab) {
    case 'tasks':
      return sortTasks(filterTasks(d.rows, route.kind, q)).map((t) => t.key);
    case 'journal': {
      const keys = filterJournal(journal, route.kind, route.stop, q)
        .reverse()
        .map((r) => r.key);
      return [...new Set(keys)];
    }
    default:
      return byKind(d.rows).map((t) => t.key);
  }
}

/** The tasks the next problem steps through, in `order`. */
export function problemKeys(order: readonly string[], d: RunDerived): string[] {
  return order.filter((k) => PROBLEMS.has(d.outcomes.get(k)?.outcome ?? 'done'));
}

/** The key `step` places from `key` in `keys`: null past either end; from a key not in the list, the first or the last. */
export function stepKey(keys: readonly string[], key: string | null, step: 1 | -1): string | null {
  const i = key === null ? -1 : keys.indexOf(key);
  if (i < 0) return (step > 0 ? keys[0] : keys[keys.length - 1]) ?? null;
  return keys[i + step] ?? null;
}

/** The next problem after `key`, from the first again past the last; null when no other task is a problem. */
export function nextProblem(problems: readonly string[], key: string | null): string | null {
  const others = problems.filter((k) => k !== key);
  if (!others.length) return null;
  const i = key === null ? -1 : problems.indexOf(key);
  return problems.slice(i + 1).find((k) => k !== key) ?? others[0]!;
}

export interface TaskBarOptions {
  /** The open task's place in the order (from 0), -1 when the order does not hold it; and the order's length. */
  at: number;
  of: number;
  prev: string | null;
  next: string | null;
  problem: string | null;
  /** The task view fills the view (the stream tab). */
  full: boolean;
  /** Key hints in the tooltips. */
  keys: boolean;
  go: (key: string) => void;
  toggleFull: () => void;
  close: () => void;
}

const icon = (path: TemplateResult): TemplateResult =>
  html`<svg viewBox="0 0 16 16" aria-hidden="true"><g fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round">${path}</g></svg>`;
const UP = svg`<path d="M4 10l4-4 4 4" />`;
const DOWN = svg`<path d="M4 6l4 4 4-4" />`;
const WIDEN = svg`<path d="M9.5 2.5h4v4M13.5 2.5 9 7M6.5 13.5h-4v-4M2.5 13.5 7 9" />`;
const NARROW = svg`<path d="M13.5 6.5h-4v-4M9.5 6.5l4-4M2.5 9.5h4v4M6.5 9.5l-4 4" />`;
const CLOSE = svg`<path d="M4 4l8 8M12 4l-8 8" />`;

/** A button's tooltip: its name, and the key that does the same when the keys work. */
const hint = (name: string, key: string, keys: boolean): string => (keys ? `${name} (${key})` : name);

/** The bar above the open task's view. */
export function taskBar(o: TaskBarOptions): TemplateResult {
  const prev = msg('Previous task');
  const next = msg('Next task');
  const close = msg('Close task detail');
  const full = o.full ? msg('Show beside the view') : msg('Show full width');
  return html`<div class="ibar">
    <button type="button" class="ib" aria-label=${prev} title=${hint(prev, '[', o.keys)} ?disabled=${!o.prev} @click=${() => o.prev && o.go(o.prev)}>${icon(UP)}</button>
    <button type="button" class="ib" aria-label=${next} title=${hint(next, ']', o.keys)} ?disabled=${!o.next} @click=${() => o.next && o.go(o.next)}>${icon(DOWN)}</button>
    ${o.at >= 0 ? html`<span class="ipos num">${msg(str`${o.at + 1} of ${o.of}`, { desc: 'The open task’s place in the list beside it: 3 of 44' })}</span>` : nothing}
    ${o.problem ? html`<button type="button" class="itext" @click=${() => o.go(o.problem!)}>${msg('Show next problem')}</button>` : nothing}
    <span class="ifill"></span>
    <button type="button" class="ib" aria-label=${full} title=${full} @click=${o.toggleFull}>${icon(o.full ? NARROW : WIDEN)}</button>
    <button type="button" class="ib" aria-label=${close} title=${hint(close, 'Esc', o.keys)} @click=${o.close}>${icon(CLOSE)}</button>
  </div>`;
}

/** Where the task pane's width is kept (this browser only), in CSS pixels. */
const WIDTH_KEY = 'contraagent:task-pane-width';
/** The narrowest task pane, and the narrowest view beside it, in CSS pixels. */
export const MIN_PANE = 360;
export const MIN_BESIDE = 420;

/** The width the reader gave the task pane, or null (the default, a share of the monitor's width). */
export function savedWidth(): number | null {
  try {
    const v = Number(globalThis.localStorage?.getItem(WIDTH_KEY));
    return Number.isFinite(v) && v >= MIN_PANE ? v : null;
  } catch {
    return null;
  }
}

export function saveWidth(px: number | null): void {
  try {
    if (px === null) globalThis.localStorage?.removeItem(WIDTH_KEY);
    else globalThis.localStorage?.setItem(WIDTH_KEY, String(Math.round(px)));
  } catch {
    /* storage blocked: the width lasts for this page */
  }
}

/** A width for the task pane in a work area `room` px wide: at least MIN_PANE, leaving MIN_BESIDE to the view. */
export const clampWidth = (px: number, room: number): number => Math.round(Math.max(MIN_PANE, Math.min(px, room - MIN_BESIDE)));

export const taskPaneStyles = css`
  /* The work area: the view, and the open task beside it. Wide: two columns with a line to drag between them.
     Narrower: the task over the view's end; a phone: the task over the whole view. */
  .work { position: relative; flex: 1 1 auto; min-height: 0; display: flex; }
  .work > main { flex: 1 1 auto; min-width: 0; }
  /* as the stream tab's view: a column of the size the pane has, whose task view's header scrolls away above its content */
  .taskpane { display: flex; flex-direction: column; min-height: 0; min-width: 0; overflow: hidden auto; background: var(--panel); container-type: size; }
  .work.split > .taskpane { flex: none; width: var(--pane-w, clamp(400px, 42cqi, 640px)); border-inline-start: 1px solid var(--line); }
  /* the line between them: 1px drawn, 7px to take */
  .grip { flex: none; width: 7px; margin-inline: -3px -4px; z-index: 3; cursor: col-resize; position: relative; background: none; border: 0; padding: 0; touch-action: none; }
  .grip::after { content: ''; position: absolute; inset-block: 0; inset-inline-start: 3px; width: 1px; background: transparent; transition: background 0.15s; }
  .grip:hover::after, .grip:focus-visible::after, .grip.drag::after { background: var(--accent); width: 2px; }
  .grip:focus-visible { outline: none; }
  .taskpane > ca-task-view { flex: 1 1 auto; min-height: 0; padding: 8px 16px 16px; }
  @container ca-monitor (max-width: 1039px) {
    .grip { display: none; }
    .work.split > .taskpane { position: absolute; inset-block: 0; inset-inline-end: 0; width: min(560px, 92cqi); z-index: 25; border-inline-start: 1px solid var(--line2);
      box-shadow: -12px 0 32px color-mix(in srgb, var(--shadow) 40%, transparent); }
  }
  @container ca-monitor (max-width: 600px) {
    .work.split > .taskpane { width: 100%; border-inline-start: 0; box-shadow: none; }
    .taskpane > ca-task-view { padding: 8px 12px 16px; }
  }

  /* The bar above the task: step, the next problem, widen or put back, close. */
  .ibar { flex: none; display: flex; align-items: center; gap: 4px; min-height: 36px; padding: 2px 8px; border-bottom: 1px solid var(--line); background: var(--panel2); }
  main.stream > .ibar { margin: calc(-1 * var(--view-top)) calc(-1 * var(--view-x)) 8px; padding-inline: calc(var(--view-x) - 4px); }
  .ib { display: inline-grid; place-items: center; width: 28px; height: 28px; padding: 0; border: 0; border-radius: var(--radius-md);
    background: none; color: var(--text-2); cursor: pointer; }
  .ib svg { width: 16px; height: 16px; }
  .ib:hover:not(:disabled) { background: var(--raise); color: var(--text); }
  .ib:disabled { color: var(--text-muted); opacity: 0.5; cursor: default; }
  .ipos { color: var(--text-muted); font-size: var(--font-size-xs); padding-inline: 6px 4px; white-space: nowrap; }
  .itext { height: 26px; padding: 0 10px; border: 1px solid var(--line2); border-radius: var(--radius-md); background: var(--card); color: var(--text);
    font: inherit; font-size: var(--font-size-xs); cursor: pointer; white-space: nowrap; }
  .itext:hover { background: var(--raise); }
  .ifill { flex: 1 1 auto; }
  @media (forced-colors: active) {
    .ib { border: 1px solid ButtonText; }
    .grip::after { background: CanvasText; }
  }
  @media (pointer: coarse) {
    .ib { width: 40px; height: 40px; }
    .itext { height: 36px; }
  }
`;
