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
 * The brand mark (angular braces around a slash and a small block, the favicon's drawing) and
 * the monitor's title. The braces and the slash take the text colour and the block the accent,
 * so the mark follows the theme; while the run is live the block fades in and out.
 */
export const brand = (title: string): TemplateResult =>
  html`<div class="brand">
    <svg viewBox="0 0 24 24" aria-hidden="true" focusable="false">
      <path class="logo-braces" d="M8 3H5v6l-2 3 2 3v6h3M16 3h3v6l2 3-2 3v6h-3" fill="none" stroke="currentColor" stroke-width="2"
        stroke-linecap="square" stroke-linejoin="miter" />
      <path d="M13.5 6.5L9.5 17.5" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="square" />
      <rect class="logo-spark" x="13" y="13.5" width="3.5" height="3.5" />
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
