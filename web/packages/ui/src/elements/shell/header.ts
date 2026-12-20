// Parts of the monitor's header: the name, the pages, the tasks that run or
// wait for an answer now, the search, and the connection to the monitor server.
import type { HostSummary, TaskRow } from '@contraagent/api';
import { msg } from '@lit/localize';
import { html, nothing, type TemplateResult } from 'lit';
import type { Page } from '../../core/view-route.js';
import { kindUnit } from '../../words/format.js';
import { stateCount } from '../../words/outcome.js';
import { trendsTip, trendsTitle } from '../../words/trends.js';
import { hostStateLabel, hostsLine } from '../../words/hosts.js';

/**
 * The brand mark (braces around a spark, the favicon's drawing) and the monitor's title.
 * The braces take the text colour and the spark goes from the accent to the agent colour,
 * so the mark follows the theme; the gradient's id is unique in the element's shadow root.
 */
export const brand = (title: string): TemplateResult =>
  html`<div class="brand">
    <svg viewBox="12 12 96 96" aria-hidden="true">
      <defs>
        <linearGradient id="brand-spark" x1="0" y1="0" x2="1" y2="1">
          <stop offset="0" class="spark-a" />
          <stop offset="1" class="spark-b" />
        </linearGradient>
      </defs>
      <g class="logo-braces" fill="none" stroke-width="14" stroke-linecap="round" stroke-linejoin="round">
        <path d="M48 22 C36 22 36 30 36 38 L36 50 C36 56 32 60 26 60 C32 60 36 64 36 70 L36 82 C36 90 36 98 48 98" />
        <path d="M72 22 C84 22 84 30 84 38 L84 50 C84 56 88 60 94 60 C88 60 84 64 84 70 L84 82 C84 90 84 98 72 98" />
      </g>
      <g class="logo-spark">
        <path d="M60 45 C61.6 56 64 58.4 75 60 C64 61.6 61.6 64 60 75 C58.4 64 56 61.6 45 60 C56 58.4 58.4 56 60 45 Z"
          fill="url(#brand-spark)" transform="translate(60 60) scale(1.15) translate(-60 -60)" />
      </g>
    </svg>
    <span title=${title}>${title}</span>
  </div>`;

/** The tooltip of a count of tasks: their names, one per line, the first eight. */
const names = (rows: readonly TaskRow[]): string =>
  [...rows.slice(0, 8).map((t) => kindUnit(t)), ...(rows.length > 8 ? [`+${rows.length - 8}`] : [])].join('\n');

/** The task after `open` in `keys`, the first again past the last. */
const after = (keys: readonly string[], open: string | null): string => keys[(keys.indexOf(open ?? '') + 1) % keys.length]!;

/**
 * The tasks that wait for an answer and those that run now, a count each, on every
 * view of a live run: a click opens the next of them beside the view (from the first
 * again past the last), their names in its tooltip.
 */
export function livePills(rows: readonly TaskRow[], open: string | null, go: (key: string) => void): TemplateResult {
  const asked = rows.filter((t) => t.outcome === 'asked');
  const running = rows.filter((t) => t.outcome === 'running');
  const pill = (list: TaskRow[], tone: 'attention' | 'running') =>
    list.length
      ? html`<button type="button" class="lpill" data-tone=${tone} title=${names(list)} @click=${() =>
          go(
            after(
              list.map((t) => t.key),
              open,
            ),
          )}>
          ${tone === 'running' ? html`<span class="live-dot" aria-hidden="true"></span>` : html`<span class="ic" aria-hidden="true">◌</span>`}
          <span class="num">${stateCount(tone === 'running' ? 'running' : 'asked', list.length)}</span>
        </button>`
      : nothing;
  return html`${pill(asked, 'attention')}${pill(running, 'running')}`;
}

/**
 * The pages: the run's views, the trends, and on a hub (`hosts` not null) the hosts, marked
 * while a host has no report. The run's views return to the run shown last.
 */
export function pageSwitch(page: Page, hosts: readonly HostSummary[] | null, go: (page: Page) => void): TemplateResult {
  const quiet = !!hosts?.some((h) => !h.up);
  const button = (p: Page, label: string, tip: string, mark = false) =>
    html`<button type="button" aria-current=${p === page ? 'page' : nothing} title=${tip || nothing} @click=${() => go(p)}
      >${mark ? html`<span class="ic" data-tone="attention" aria-hidden="true">◌</span>` : nothing}${label}${
        mark ? html`<span class="sr">${hostStateLabel({ up: false })}</span>` : nothing
      }</button>`;
  return html`<nav class="pages" aria-label=${msg('Pages')}>
    ${button('', msg('Runs', { id: 'page-runs', desc: 'The page of a run’s views, beside Trends and Hosts' }), '')}
    ${button('trends', trendsTitle(), trendsTip())}
    ${hosts ? button('hosts', msg('Hosts'), hostsLine(hosts), quiet) : nothing}
  </nav>`;
}

/** The search's button: its name, and its keys when they work. */
export function searchButton(keys: boolean, open: () => void): TemplateResult {
  const mac = /Mac|iP(hone|ad)/.test(globalThis.navigator?.platform ?? '');
  const chord = mac ? '⌘K' : 'Ctrl K';
  return html`<button type="button" class="search" aria-haspopup="dialog" title=${keys ? `${msg('Search')} (${chord})` : msg('Search')} @click=${open}>
    <svg viewBox="0 0 16 16" aria-hidden="true"><g fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round"><circle cx="7" cy="7" r="4.5" /><path d="M10.5 10.5 14 14" /></g></svg>
    <span class="search-l">${msg('Search')}</span>${keys ? html`<kbd aria-hidden="true">${chord}</kbd>` : nothing}
  </button>`;
}

/** Whether the feed is connected: a dot while it holds, with its words as its name and tooltip; once lost, the words on screen. */
export const connection = (connected: boolean): TemplateResult => {
  if (!connected) {
    const words = msg('Not connected to the monitor server');
    return html`<span class="lpill off" data-tone="attention" title=${words}><span class="ic" aria-hidden="true">◌</span>${msg('Not connected')}</span>`;
  }
  const words = msg('Connected to the monitor server');
  return html`<span role="img" aria-label=${words} title=${words}><span class="live-dot"></span></span>`;
};
