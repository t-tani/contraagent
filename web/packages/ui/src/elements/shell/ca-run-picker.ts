import { elapsedS, hostGroups, hostOf, runActivity, runIdOf, type HostSummary, type RunSummary } from '@contraagent/api';
import { localized, msg, str } from '@lit/localize';
import { LitElement, css, html, nothing } from 'lit';
import { customElement, property, query, state } from 'lit/decorators.js';
import { emit } from '../../core/events.js';
import type { Page } from '../../core/view-route.js';
import { trendsTitle, trendsTip } from '../../words/trends.js';
import { facts, fmtDur, localTime, relAgo } from '../../words/format.js';
import { costFact, listPriceFact, listPriceTip } from '../../words/cost.js';
import { runMark, stateCount } from '../../words/index.js';
import { accountsLine, accountsTip } from '../../words/quota.js';
import { hostFact, noReportLabel, hostStateSince, hostsLine, lastReport, runCount } from '../../words/hosts.js';
import { runTone } from '../../lib/tone.js';
import { toneAttr } from '@contraagent/elements';
import { pill, statusWord } from '@contraagent/elements/primitives';
import { base } from '@contraagent/elements/styles';

const took = (r: RunSummary) => elapsedS(r);

/**
 * A key pressed while an input method composes text (Japanese, Chinese, Korean): it
 * belongs to the input method, which uses Enter to confirm, Escape to cancel and the
 * arrow keys to choose. Safari reports the confirming Enter after the composition
 * ended, with the key code 229.
 */
const composing = (e: KeyboardEvent): boolean => e.isComposing || e.keyCode === 229;

/** The id of the option at `i` in the visible list. */
const optionId = (i: number) => `run-${i}`;

/** The tasks a run's line counts after those done, by how they ended. */
const COUNTED = ['failed', 'not_started', 'partial', 'skipped', 'cancelled', 'running', 'asked', 'waiting', 'not_run'] as const;

const ago = (r: RunSummary) => {
  const t = Date.parse(r.last_ts || '');
  return Number.isNaN(t) ? Infinity : (Date.now() - t) / 1000;
};

/**
 * The run switcher: runs grouped by recency, searchable, keyboard driven. A
 * dialog: its search field (a combobox) holds the focus while it is open (Tab
 * stays in it), and the arrow keys move through the list
 * (`aria-activedescendant`). Sends `ca-select-run` for a pick and `ca-close`
 * when it should be closed (Escape, or a pick); the host returns the focus.
 *
 * While nothing is searched, the first options are the pages of no run: the
 * trends, and on a hub the hosts. On a hub (`hub`), the runs are grouped by host,
 * each group headed by its host's state; a host filter (a select, the dialog's
 * second Tab stop) shows one host's runs.
 *
 * @fires ca-select-run - `{run}`: a run was picked
 * @fires ca-navigate - `{page, run: ''}`: a page of no run was picked (`trends`, or on a hub `hosts`)
 * @fires ca-close - the picker should close
 */
@customElement('ca-run-picker')
@localized()
export class CaRunPicker extends LitElement {
  static override styles = [
    base,
    css`
      :host { position: absolute; top: 46px; width: min(580px, calc(100cqi - 24px)); max-height: min(72dvh, 660px);
        display: flex; flex-direction: column; background: var(--panel); border: 1px solid var(--line2); border-radius: var(--radius-lg);
        box-shadow: 0 16px 40px color-mix(in srgb, var(--shadow) 55%, transparent); opacity: 0; transform: translateY(-4px);
        pointer-events: none; z-index: 40; visibility: hidden; container-type: inline-size;
        transition: opacity 0.16s var(--ease), transform 0.16s var(--ease), visibility 0s linear 0.16s; }
      /* Visible (and focusable) at once when it opens; hidden only after it has faded out. */
      :host([open]) { opacity: 1; transform: none; pointer-events: auto; visibility: visible; transition-delay: 0s; }
      .search { padding: 8px; border-bottom: 1px solid var(--line); }
      input, select { background: var(--well); border: 1px solid var(--line-field); color: var(--text); border-radius: var(--radius-md); font: inherit; }
      input { width: 100%; height: 34px; padding: 0 10px; }
      :is(input, select):focus-visible { outline-offset: -1px; }
      .list { overflow: auto; padding: 6px; overscroll-behavior: contain; }
      @media (pointer: coarse) { input, select { height: 40px; font-size: max(1rem, var(--font-size-sm)); } }
      .group { font-size: var(--font-size-xs); font-weight: 600; color: var(--text-muted); padding: 10px 9px 4px; }
      .group .n { font-weight: 400; margin-left: 4px; }
      .item { display: grid; grid-template-columns: 12px minmax(0, 1fr) auto; gap: 3px 10px; align-items: center;
        padding: 7px 9px; border-radius: var(--radius-md); cursor: pointer; }
      .item:hover, .item.kb { background: var(--raise); }
      .item.cur { background: var(--accent-bg); }
      @media (forced-colors: active) {
        .item.kb { outline: 2px solid Highlight; outline-offset: -2px; }
        .item.cur { border-inline-start: 3px solid Highlight; }
      }
      .nm { font-weight: 600; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      .when { font-size: var(--font-size-xs); color: var(--text-muted); white-space: nowrap; }
      /* A narrow picker (the host is a container): what a page shows goes under its name. */
      @container (max-width: 480px) {
        .when.page { grid-column: 2 / 4; white-space: normal; }
      }
      .sub { grid-column: 2 / 4; display: flex; gap: 7px; flex-wrap: wrap; font-size: var(--font-size-xs); color: var(--text-muted); }
      /* a hub: the host filter beside the search field, a header per host, the hosts page as the first option */
      .row { display: flex; gap: 8px; }
      select { max-width: 40%; padding: 0 8px; }
      .host { display: flex; gap: 8px; flex-wrap: wrap; color: var(--text-2); border-top: 1px solid var(--line); margin-top: 6px; }
      .host b { font-family: var(--mono); color: var(--text); }
      .host .n { margin-left: auto; }
      .when[data-tone] { color: var(--tone); font-weight: 600; }
    `,
  ];

  @property({ attribute: false }) runs: RunSummary[] = [];
  /** The run shown now. */
  @property() current = '';
  @property({ type: Boolean, reflect: true }) open = false;
  /** The runs come from many hosts (`Info.hosts`): group them by host, with a host filter and the hosts page. */
  @property({ type: Boolean }) hub = false;
  /** The host list (a hub). */
  @property({ attribute: false }) hosts: HostSummary[] = [];
  /** The page of no run shown now (`trends`, `hosts`; it is the current option); '' while a run is shown. */
  @property() page: Page = '';
  @state() private q = '';
  /** A hub: only this host's runs; '' for every host. */
  @state() private host = '';
  /** The keyboard's place in the visible list; -1 for none. */
  @state() private kb = -1;
  @query('input') private input!: HTMLInputElement;
  @query('select') private select!: HTMLSelectElement | null;

  override connectedCallback(): void {
    super.connectedCallback();
    this.setAttribute('role', 'dialog');
  }

  protected override willUpdate(): void {
    this.setAttribute('aria-label', msg('Runs'));
  }

  protected override updated(changed: Map<string, unknown>): void {
    if (changed.has('open') && this.open) {
      this.q = '';
      this.kb = -1;
      setTimeout(() => this.input?.focus(), 30);
    }
  }

  /**
   * The runs the search and the host filter leave, in groups, in list order:
   * by host on a hub, each headed by its host's id, its state (attention once
   * its reports stopped) and how many of its runs are listed; else by recency.
   * Each group: its accessible name, its header, its runs.
   */
  private groups(): [string, unknown, RunSummary[]][] {
    const q = this.q.toLowerCase().trim();
    const rows = this.runs.filter(
      (r) =>
        (!q || r.run.toLowerCase().includes(q) || (r.run_group || '').toLowerCase().includes(q)) && (!this.host || r.host_id === this.host),
    );
    if (this.hub) {
      return hostGroups(rows, this.hosts).map(({ hostId, host: h, runs }) => {
        const id = hostId || hostFact('');
        const state = h ? hostStateSince(h) : '';
        const n = runCount(runs.length);
        return [
          facts(id, state, n),
          html`<b>${id}</b>${h ? statusWord({ text: state, tone: h.up ? 'done' : 'attention', title: lastReport(h) }) : nothing}<span class="n">${n}</span>`,
          runs,
        ];
      });
    }
    const old = (r: RunSummary) => !r.running && ago(r) >= 86400;
    return (
      [
        [msg('Running'), rows.filter((r) => r.running)],
        [msg('Last 24 hours'), rows.filter((r) => !r.running && !old(r))],
        [msg('Older'), rows.filter(old)],
      ] as const
    ).map(([name, rs]) => [name, html`${name} <span class="n">${rs.length}</span>`, rs]);
  }

  /** A run, or a page of no run. */
  private pick(r: Option): void {
    this.close();
    if (typeof r === 'string') {
      if (r !== this.page) emit(this, 'ca-navigate', { page: r, run: '' });
    } else if (r.run !== this.current || this.page) emit(this, 'ca-select-run', { run: r.run });
  }

  private close(): void {
    emit(this, 'ca-close', {});
  }

  /** The dialog's keys: Escape closes; Tab stays in the dialog, between the search field and (on a hub) the host filter. */
  private onDialogKey(e: KeyboardEvent): void {
    if (composing(e)) return;
    if (e.key === 'Escape') this.close();
    else if (e.key === 'Tab') {
      e.preventDefault();
      (e.target === this.input && this.hub ? this.select : this.input)?.focus();
    }
  }

  /** The search field's keys: the arrow keys move through the options, Enter picks one. */
  private onKey(e: KeyboardEvent, opts: Option[]): void {
    if (composing(e)) return;
    if (e.key === 'ArrowDown') this.kb = Math.min(opts.length - 1, this.kb + 1);
    else if (e.key === 'ArrowUp') this.kb = Math.max(0, this.kb - 1);
    else if (e.key === 'Enter') {
      // The focus goes back to the button that opened the picker: this Enter must not press it.
      e.preventDefault();
      const r = opts[Math.max(0, this.kb)];
      if (r !== undefined) this.pick(r);
      return;
    } else return;
    e.preventDefault();
    void this.updateComplete.then(() => this.renderRoot.querySelector('.item.kb')?.scrollIntoView({ block: 'nearest' }));
  }

  override render() {
    const groups = this.groups().filter((g) => g[2].length);
    const rows = groups.flatMap((g) => g[2]);
    const pages = this.pages();
    const opts: Option[] = [...pages, ...rows];
    const active = opts[this.kb] !== undefined ? optionId(this.kb) : nothing;
    const search = html`<input type="search" placeholder=${msg('Search runs')} aria-label=${msg('Search runs')} autocomplete="off" autocapitalize="off" spellcheck="false" .value=${this.q}
      role="combobox" aria-expanded=${opts.length ? 'true' : 'false'} aria-controls="runs" aria-autocomplete="list" aria-activedescendant=${active}
      @input=${(e: Event) => {
        this.q = (e.target as HTMLInputElement).value;
        this.kb = 0;
      }}
      @keydown=${(e: KeyboardEvent) => this.onKey(e, opts)} />`;
    let i = 0;
    return html`<div class="search" @keydown=${(e: KeyboardEvent) => this.onDialogKey(e)}>
        ${this.hub ? html`<div class="row">${search}${this.hostFilter()}</div>` : search}
      </div>
      <div class="list" @mousedown=${(e: MouseEvent) => e.preventDefault()}>
        ${
          opts.length
            ? html`<div id="runs" role="listbox" aria-label=${msg('Runs')}>
              ${pages.map((p) => this.item(p, i++))}
              ${groups.map(
                ([name, head, rs]) => html`<div role="group" aria-label=${name}>
                  <div class="group${this.hub ? ' host' : ''}" aria-hidden="true">${head}</div>
                  ${rs.map((r) => this.item(r, i++))}
                </div>`,
              )}
            </div>`
            : html`<div class="blank"><span>${msg('No runs match the search')}</span></div>`
        }
      </div>`;
  }

  /** The pages of no run, the first options while nothing is searched: the trends, and on a hub the hosts. */
  private pages(): PageOption[] {
    if (this.q.trim()) return [];
    return this.hub ? ['trends', 'hosts'] : ['trends'];
  }

  /** The host filter: every host with runs. */
  private hostFilter() {
    return html`<select aria-label=${msg('Host')} title=${msg('Host')}
      @change=${(e: Event) => {
        this.host = (e.target as HTMLSelectElement).value;
        this.kb = -1;
      }}>
      <option value="" ?selected=${!this.host}>${msg('All hosts')}</option>
      ${hostGroups(this.runs, this.hosts).map((g) => html`<option value=${g.hostId} ?selected=${g.hostId === this.host}>${g.hostId || hostFact('')}</option>`)}
    </select>`;
  }

  /** Tasks by how they ended, as the run's own page counts them, how long it took, its cost and its list-price estimate: one line. */
  private counts(r: RunSummary): string {
    const t = r.tasks;
    const parts = [msg(str`${t.done} of ${t.total} tasks done`)];
    for (const state of COUNTED) {
      const n = t[state];
      if (n) parts.push(stateCount(state, n));
    }
    const s = took(r);
    if (s != null) parts.push(msg(str`took ${fmtDur(s)}`));
    parts.push(costFact(r.cost_usd, r.cost_unknown), listPriceFact(r.list_price_usd));
    const usage = accountsLine(r.quota ?? []);
    if (usage) parts.push(usage);
    return facts(...parts);
  }

  /** The run's state where its age goes: running, no report from its host (a hub), or how long ago it was last active. */
  private when(r: RunSummary) {
    const a = runActivity(r);
    const at = localTime(r.last_ts, true);
    const quiet = a === 'unresponsive';
    return html`<span class="when" data-tone=${quiet ? 'attention' : nothing} data-mark=${quiet ? 'pending' : nothing}
      title=${quiet ? facts(lastReport(hostOf(this.hosts, r)), msg(str`Last activity ${at}`)) : at}
      >${a === 'running' ? msg('running') : quiet ? noReportLabel() : relAgo(r.last_ts)}</span>`;
  }

  /** An option: a run, or a page of no run. */
  private item(o: Option, i: number) {
    const page = typeof o === 'string';
    const cur = page ? o === this.page : !this.page && o.run === this.current;
    const cls = `item${cur ? ' cur' : ''}${i === this.kb ? ' kb' : ''}`;
    // An option of the listbox: the search field keeps the focus and names the active option (`aria-activedescendant`).
    return html`<div class=${cls} id=${optionId(i)} role="option" aria-selected=${i === this.kb ? 'true' : 'false'}
      aria-current=${cur ? (page ? 'page' : 'true') : nothing} @click=${() => this.pick(o)}>
      ${page ? this.pageOption(o) : this.runOption(o)}
    </div>`;
  }

  /** A run's option: its status dot, its name (on a hub, without the host its group names), its state or age, its run group and its counts. */
  private runOption(r: RunSummary) {
    const mark = runMark(r);
    return html`<span class="dot" data-tone=${toneAttr(runTone(runActivity(r), r.tasks))} aria-hidden="true"></span><span class="nm"
        title=${this.hub ? r.run : nothing}>${this.hub ? runIdOf(r) : r.run}${mark ? html` ${pill({ ...mark, tone: 'muted' })}` : nothing}</span>
      ${this.when(r)}
      <span class="sub">
        ${r.run_group && r.run_group !== runIdOf(r) ? html`<span>${msg(str`Run group ${r.run_group}`)}</span>` : nothing}
        <span title=${[accountsTip(r.quota ?? []), listPriceTip(r.list_price_usd)].filter(Boolean).join('\n\n')}>${this.counts(r)}</span>
      </span>`;
  }

  /** A page of no run's option: its sign and its name, and for the hosts the line that sums them up. */
  private pageOption(page: PageOption) {
    if (page === 'hosts') {
      return html`<span aria-hidden="true">⊞</span><span class="nm">${msg('Hosts')}</span><span class="when page">${hostsLine(this.hosts)}</span>`;
    }
    return html`<span aria-hidden="true">▥</span><span class="nm" title=${trendsTip()}>${trendsTitle()}</span>`;
  }
}

/** A page of no run, as an option. */
type PageOption = Exclude<Page, ''>;

/** An option of the list: a run, or a page of no run. */
type Option = RunSummary | PageOption;

declare global {
  interface HTMLElementTagNameMap {
    'ca-run-picker': CaRunPicker;
  }
}
