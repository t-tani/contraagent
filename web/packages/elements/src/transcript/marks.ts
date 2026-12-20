// The transcript's drawn marks, in lines of the current colour and hidden from
// screen readers: a tool's icon before its name, and the marks on the line of
// time that are more than a dot (how a section ended, an event). The other marks
// on the line are shapes of the styles (`.mk`).
import { html, svg, type SVGTemplateResult, type TemplateResult } from 'lit';

/** A pen (`edit`, `write`), a lens (`grep`, `glob`), a box with a box inside (`task`, `agent`). */
const PEN = svg`<path d="M7.8 2l2.2 2.2L4.2 10H2V7.8z" />`;
const LENS = svg`<circle cx="5.2" cy="5.2" r="3.2" /><path d="M7.8 7.8L10.2 10.2" />`;
const BOX = svg`<rect x="1.5" y="1.5" width="9" height="9" /><rect x="4.2" y="4.2" width="3.6" height="3.6" fill="currentColor" stroke="none" />`;

/** The tools' icons by a card's `data-tool`, in a 12-unit square. */
const TOOLS = new Map<string, SVGTemplateResult>([
  ['bash', svg`<path d="M2 3.5L5 6 2 8.5M6.5 8.5H10" />`],
  ['read', svg`<path d="M2.5 1.5h7v9h-7zM4.5 4.5h3M4.5 6.5h3M4.5 8.5h1.8" />`],
  ['edit', PEN],
  ['write', PEN],
  ['grep', LENS],
  ['glob', LENS],
  ['task', BOX],
  ['agent', BOX],
  ['web-search', svg`<circle cx="6" cy="6" r="4.5" /><path d="M1.8 6h8.4M6 1.5c1.4 1.4 1.4 7.6 0 9M6 1.5c-1.4 1.4-1.4 7.6 0 9" />`],
  ['web-fetch', svg`<path d="M6 2v6.5M3.5 6.2L6 8.8l2.5-2.6M2.5 10.5h7" />`],
]);
/** Any other tool's icon: a grid. */
const ANY_TOOL = svg`<path d="M2 4h8M2 8h8M4 2v8M8 2v8" />`;

/** A tool's icon, 12 × 12 px, before its name (`.tic`). */
export const toolIcon = (tool: string): TemplateResult =>
  html`<svg class="tic" viewBox="0 0 12 12" width="12" height="12" fill="none" stroke="currentColor" stroke-width="1.3" stroke-linecap="square"
    aria-hidden="true" focusable="false">${TOOLS.get(tool) ?? ANY_TOOL}</svg>`;

/** How a section ended, 10 × 10 px: a check when it is done, else a cross. */
export const verdictMark = (done: boolean): TemplateResult =>
  html`<svg viewBox="0 0 10 10" width="10" height="10" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="square"
    aria-hidden="true" focusable="false">${done ? svg`<path d="M1.8 5.2L4 7.4 8.4 2.8" />` : svg`<path d="M2.2 2.2l5.6 5.6M7.8 2.2l-5.6 5.6" />`}</svg>`;

/** The events' marks by key, in a 10-unit square. */
const EVENTS = new Map<string, SVGTemplateResult>([
  // a circle that comes back round, its head at the top right
  ['retry', svg`<path d="M8.4 6A3.6 3.6 0 1 1 7.5 2.6" /><path d="M8.2 1v2.2H6" />`],
]);
/** Any other event's mark: a square. */
const ANY_EVENT = svg`<rect x="2.5" y="2.5" width="5" height="5" />`;

/** An event's mark, 10 × 10 px, by its key (`retry`). */
export const eventMark = (key: string): TemplateResult =>
  html`<svg viewBox="0 0 10 10" width="10" height="10" fill="none" stroke="currentColor" stroke-width="1.3" stroke-linecap="square"
    aria-hidden="true" focusable="false">${EVENTS.get(key) ?? ANY_EVENT}</svg>`;
