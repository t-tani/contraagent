import {
  createExportClient,
  deriveRun,
  isRunLive,
  liveActivities,
  MonitorStore,
  hostOf,
  openExportFeed,
  runActivity,
  runIdOf,
  runRow,
  tryCounts,
  type MonitorSnapshot,
  type RunDerived,
} from '@contraagent/api';
import { localized, msg, str } from '@lit/localize';
import { LitElement, html, nothing, type PropertyValues } from 'lit';
import { customElement, property, query, state } from 'lit/decorators.js';
import type {
  ChooseLocaleDetail,
  ChooseThemeDetail,
  FilterDetail,
  NavigateDetail,
  OpenTaskDetail,
  SelectRunDetail,
} from '../../core/events.js';
import { LOCALE_NAMES, allLocales, chooseLocale, configureLocales, getLocale, isLocale, type Locale } from '../../core/i18n.js';
import { LocalMemory, flushMemory, keepMemory, memoryOf } from '../../core/memory.js';
import { ScrollMemory } from '../../core/scroll.js';
import type { ViewRoute, ViewRoutePatch, Tab } from '../../core/view-route.js';
import { ViewRouter, type ViewRouteCause, type ViewRouterMode } from '../../core/view-router.js';
import { LocaleController } from '../../controllers/locale.js';
import { ShortcutsController, isShortcutScope, type ShortcutScope } from '../../controllers/shortcuts.js';
import { ThemeController } from '../../controllers/theme.js';
import { runLine, runLineAccounts, shownTasksLine, shownTriesLine } from '../../words/index.js';
import { facts } from '../../words/format.js';
import { filterJournal, filterTasks } from '../../adapters/filters.js';
import { runMark, runState } from '../../words/run-line.js';
import { exportTip, exportedLabel } from '../../words/export.js';
import { apiErrorLine } from '../../words/api-error.js';
import { accountsTip } from '../../words/quota.js';
import { hostFact, hostsLine, lastReport, noReportLabel } from '../../words/hosts.js';
import { pill } from '@contraagent/elements/primitives';
import { runTone, type Tone } from '../../lib/tone.js';
import { RovingFocusController, toneAttr } from '@contraagent/elements';
import '@contraagent/elements/segmented/define';
import { base } from '@contraagent/elements/styles';
import { adoptThemes, hostThemeStyles, rememberTheme, type ThemeChoice, type ThemeName } from '@contraagent/elements/themes';
import { endToast, rowToast, type CaToasts } from './ca-toasts.js';
import { monitorStyles } from './styles.js';
import { monitorTabs, revealTab, tabBar, tabId, tabStyles } from './tabs.js';
import { brand, connection, nowLine } from './header.js';
import { tabView } from './views.js';
import './ca-hosts.js';
import './ca-run-picker.js';
import './ca-toasts.js';
import './ca-settings.js';
import type { KeyHint } from './ca-settings.js';
import '../trends/ca-trends.js';
import { browserZone, runGroups, trendsQuery } from '../../lib/trends.js';
import { trendsTip, trendsTitle } from '../../words/trends.js';

/** Applies a typed filter to the URL after the reader stops typing, so the history is not written per key. */
const Q_DEBOUNCE_MS = 250;

/**
 * The whole monitor: header, run switcher, tabs, filters and the views, live.
 * It owns the data (`MonitorStore`) and the view route (`ViewRouter`); every view below
 * it only renders what it is given and sends `ca-*` events back up.
 */
@customElement('ca-monitor')
@localized()
export class CaMonitor extends LitElement {
  static override styles = [hostThemeStyles, base, tabStyles, monitorStyles];

  /**
   * Where the monitor's API is served, such as `http://127.0.0.1:8787`, or a
   * path of this page's origin, such as `/monitor` (`contraagent monitor
   * --base-path` writes it into the page it serves); '' is this page's origin.
   * A server on another origin must allow this page's
   * (`contraagent monitor --cors-origin`). It takes effect whenever it is set,
   * before or after the element connects: a change closes the old server's
   * feeds and opens the run named by `run`, else the new server's newest run.
   * A request that gets no JSON answer (a network error, a status outside 2xx,
   * or an HTML page from a server without the API) is shown above the view,
   * with its URL and cause, and written to the console.
   */
  @property({ attribute: 'base-url' }) baseUrl = '';
  /**
   * An export to read instead of a server (`contraagent monitor export`): its `data/`
   * directory, relative to the page (`export="data/"`) or absolute. The monitor then
   * makes no request to an API and opens no feed: it reads the export's files, which
   * hold no transcripts and no processes. Set, it outranks `base-url`.
   */
  @property({ attribute: 'export' }) exportUrl = '';
  /**
   * `url`: the monitor is the page. The view route lives in the address bar (Back
   * and reload return to it), and the monitor sets the page's title, `lang` and
   * theme. `memory`: for a monitor embedded in another page. The view route, the
   * scroll positions and the open sections live in the element, and the page's
   * URL, history, title and `<html>` attributes stay the host's. A change after
   * connecting takes effect at once: `memory` keeps the view route shown, `url`
   * reads the address bar's.
   */
  @property() history: ViewRouterMode = 'url';
  /**
   * Where the single-key shortcuts (1 to 9 for the tabs, `r` for the runs, `/`
   * for the filter) work: `page`, anywhere in the page except in a text field;
   * `element`, only while the focus is inside the monitor; `off`, nowhere.
   * Unset: `page` with `history="url"`, `element` with `history="memory"`.
   */
  @property() shortcuts: ShortcutScope | '' = '';
  /**
   * The run to open first (in `memory` mode, or when the URL names none). A
   * change after connecting opens that run.
   */
  @property() run = '';
  /**
   * The language to show (`en`, `ja`). Unset: the reader's earlier choice, else
   * the browser's language. The header's switch changes it and remembers it.
   */
  @property() locale: Locale | '' = '';
  /**
   * The theme: `contraagent-dark`, `contraagent-light`, `system` (one of the two,
   * as the system's colour scheme), `github-dark`, `github-light`, `one-dark`,
   * `nord` or `high-contrast`. Unset: the reader's earlier choice, else
   * `system`. The settings in the header change it and remember it. The
   * theme shown is reflected as `data-ca-theme` (on `<html>` too, with `history="url"`).
   */
  @property() theme: ThemeChoice | '' = '';
  /** Reflects whether the run is live (the logo moves). */
  @property({ type: Boolean, reflect: true }) live = false;

  @state() private snap!: MonitorSnapshot;
  @state() private viewRoute!: ViewRoute;
  @state() private pickerOpen = false;
  /** The filter text as typed, ahead of the URL. */
  @state() private qDraft: string | null = null;

  @query('main') private main!: HTMLElement;
  @query('ca-toasts') private toasts!: CaToasts;
  @query('.runbtn') private runBtn!: HTMLButtonElement;
  @query('ca-run-picker') private picker!: HTMLElement;

  private readonly themes = new ThemeController(this, { theme: () => this.theme, pageWide: () => this.history === 'url' });

  /** One tab stop for the tab list, on the selected tab; the arrow keys, Home and End move between the tabs. */
  private readonly tabFocus = new RovingFocusController(this, {
    items: () => [...this.renderRoot.querySelectorAll<HTMLElement>('[role="tablist"] [role="tab"]')],
    layout: 'horizontal',
    wrap: true,
  });
  private store!: MonitorStore;
  private viewRouter!: ViewRouter;
  /** The `baseUrl` the store was made for, and the `history` the view router was. */
  private storeBase = '';
  private viewRouterMode: ViewRouterMode = 'url';
  /** Stop listening to the store. */
  private readonly storeCleanups: (() => void)[] = [];
  private readonly mainScroll = new ScrollMemory('main', () => memoryOf(this));
  private pendingScroll: ViewRouteCause | null = null;
  private qTimer: ReturnType<typeof setTimeout> | null = null;
  private readonly cleanups: (() => void)[] = [];
  /** The scroll positions and open sections, with `history="memory"`. */
  private readonly localMemory = new LocalMemory();
  /** Closes the run picker on a click outside it; listened for on the document only while the picker is open. */
  private readonly onOutsideClick = (e: MouseEvent): void => {
    if (!e.composedPath().some((n) => n instanceof HTMLElement && (n.localName === 'ca-run-picker' || n.classList.contains('runbtn'))))
      this.pickerOpen = false;
  };
  private outsideClickOn = false;
  private readonly language: LocaleController;
  /** Whether the elements can switch language: false when the page configured Lit Localize itself. */
  private locales = false;

  constructor() {
    super();
    this.language = new LocaleController(this, { locale: () => this.locale, pageWide: () => this.history === 'url' });
    new ShortcutsController(
      this,
      (e) => this.onKey(e),
      () => this.shortcutScope,
    );
  }

  /** The first paint waits for the reader's language: its module loads when first chosen. */
  protected override async scheduleUpdate(): Promise<unknown> {
    await this.language.ready;
    return super.scheduleUpdate();
  }

  override connectedCallback(): void {
    // Set up here, not at import: a page that only imports the package keeps its own setup.
    this.locales = configureLocales();
    adoptThemes(this.ownerDocument);
    super.connectedCallback();
    this.openStore();
    this.openViewRouter();
    void this.store.start();
    this.cleanups.push(() => this.listenOutside(false));
    this.addEventListener('ca-open-task', (e: CustomEvent<OpenTaskDetail>) => {
      this.navigate({ tab: 'stream', key: e.detail.key, ...(e.detail.view ? { view: e.detail.view } : {}) });
    });
    this.addEventListener('ca-navigate', (e: CustomEvent<NavigateDetail>) => {
      const { replace, ...patch } = e.detail;
      this.navigate(patch, { replace: replace === true });
    });
    this.addEventListener('ca-select-run', (e: CustomEvent<SelectRunDetail>) => this.navigate({ run: e.detail.run, page: '' }));
    this.addEventListener('ca-filter', (e: CustomEvent<FilterDetail>) => this.navigate(e.detail));
    this.addEventListener('ca-choose-theme', (e: CustomEvent<ChooseThemeDetail>) => {
      this.theme = e.detail.theme;
      rememberTheme(e.detail.theme);
    });
    this.addEventListener('ca-choose-locale', (e: CustomEvent<ChooseLocaleDetail>) => {
      if (isLocale(e.detail.locale)) this.pickLocale(e.detail.locale);
    });
  }

  /** Where the store reads: an export's files, else the server at `baseUrl`. */
  private get source(): string {
    return this.exportUrl ? `export:${this.exportUrl}` : this.baseUrl;
  }

  /** A store for the export, else for `baseUrl`, shown and listened to; not started. */
  private openStore(): void {
    this.storeBase = this.source;
    if (this.exportUrl) {
      const client = createExportClient(new URL(this.exportUrl, this.ownerDocument.baseURI).href);
      this.store = new MonitorStore({ client, openRunFeed: openExportFeed(client), runsEveryMs: 0 });
    } else this.store = new MonitorStore({ baseUrl: this.baseUrl });
    this.show(this.store.snapshot);
    this.storeCleanups.push(
      this.store.subscribe((s) => {
        this.show(s);
        this.pickDefaultRun();
      }),
      this.store.onNewRow((row) => {
        const toast = this.onOverview() ? null : rowToast(row, this.snap.run);
        if (toast) this.toasts?.show(...toast);
      }),
    );
  }

  private closeStore(): void {
    for (const fn of this.storeCleanups.splice(0)) fn();
    this.store.stop();
  }

  /**
   * A view router for `history`, started at the `run` property's run; when it replaces
   * another view router, `memory` starts at the view route shown and `url` at the address bar's.
   */
  private openViewRouter(): void {
    this.viewRouterMode = this.history;
    keepMemory(this, this.history === 'memory' ? this.localMemory : null);
    this.viewRouter = new ViewRouter(
      this.history,
      (viewRoute, cause) => this.onViewRoute(viewRoute, cause),
      this.startRoute(),
      flushMemory,
    );
    this.viewRouter.start();
  }

  /** What a new view router starts at: the `run` property's run at first; when it replaces another, the view route shown in `memory` mode and the address bar alone in `url` mode. */
  private startRoute(): ViewRoutePatch {
    if (!this.viewRoute) return this.run ? { run: this.run } : {};
    return this.history === 'memory' ? this.viewRoute : {};
  }

  /**
   * A connection property changed while connected: a new `base-url` gets a new
   * store (the feeds of the old one close) and the run named by `run`, else the
   * newest of the new server's; a new `history` gets a new view router; a new `run` opens it.
   */
  protected override willUpdate(changed: PropertyValues<this>): void {
    if (!this.isConnected || !this.store) return;
    if (this.source !== this.storeBase) {
      this.closeStore();
      this.openStore();
      this.navigate({ run: this.run }, { replace: true });
      this.store.selectRun(this.viewRoute.run);
      void this.store.start();
    }
    if (this.history !== this.viewRouterMode) {
      this.viewRouter.stop();
      this.openViewRouter();
    }
    if (changed.has('run') && changed.get('run') !== undefined && this.run) this.navigate({ run: this.run });
  }

  /** Show a new snapshot of the data, and whether the run is live; write a new API failure to the console. */
  private show(snap: MonitorSnapshot): void {
    // A new failure of the API goes to the console too, as the view says it.
    if (snap.error && snap.error !== this.snap?.error) console.error(apiErrorLine(snap.error));
    const was = this.snap ? { run: this.snap.run, live: this.live } : null;
    this.snap = snap;
    this.live = isRunLive(snap.state, runRow(snap.runs, snap.run));
    // The run shown ended: a toast for a reader away from the overview, whose state says it there.
    if (was?.live && !this.live && was.run === snap.run && snap.state.ready && !this.onOverview())
      this.toasts?.show(...endToast(snap.run, snap.state.plan));
  }

  /** The overview is on screen: it shows every row as it comes and how the run ended, so no toast says them again. */
  private onOverview(): boolean {
    return this.viewRoute?.page === '' && this.viewRoute.tab === 'overview';
  }

  /** Where the single-key shortcuts work now: the `shortcuts` property, else by `history`. */
  private get shortcutScope(): ShortcutScope {
    return isShortcutScope(this.shortcuts) ? this.shortcuts : this.history === 'url' ? 'page' : 'element';
  }

  /** Listen for a click outside the run picker on the document (while it is open), or stop. */
  private listenOutside(on: boolean): void {
    if (on === this.outsideClickOn) return;
    this.outsideClickOn = on;
    if (on) document.addEventListener('click', this.onOutsideClick);
    else document.removeEventListener('click', this.onOutsideClick);
  }

  /** The theme shown now. */
  get shownTheme(): ThemeName {
    return this.themes.shown;
  }

  override disconnectedCallback(): void {
    super.disconnectedCallback();
    for (const fn of this.cleanups.splice(0)) fn();
    keepMemory(this, null);
    this.viewRouter.stop();
    this.closeStore();
    this.mainScroll.detach();
  }

  /** Go elsewhere: the view route changes, and with it the URL (pushing an entry for a new place). */
  navigate(patch: ViewRoutePatch, opts: { replace?: boolean } = {}): void {
    this.viewRouter.navigate(patch, opts);
  }

  private onViewRoute(viewRoute: ViewRoute, cause: ViewRouteCause): void {
    const before = this.viewRoute;
    this.viewRoute = viewRoute;
    if (cause !== 'replace') this.qDraft = null;
    this.store.selectRun(viewRoute.run);
    // Another tab of the same trends shows what is loaded already.
    const sameTrends = before?.page === 'trends' && JSON.stringify(trendsQuery(before)) === JSON.stringify(trendsQuery(viewRoute));
    if (viewRoute.page !== 'trends') this.store.closeTrends();
    else if (!sameTrends) void this.store.loadTrends(trendsQuery(viewRoute));
    this.pickDefaultRun();
    // A new place starts at the top; another selection in the same one (a definition, a view of the same task, the graph's) keeps the position.
    const samePlace =
      !!before &&
      before.page === viewRoute.page &&
      before.run === viewRoute.run &&
      before.tab === viewRoute.tab &&
      before.key === viewRoute.key;
    if (cause !== 'replace' && !(cause === 'push' && samePlace)) this.pendingScroll = cause;
  }

  /**
   * With no run named, open the most recent one (replacing the entry: it is a
   * default, not a step). The hosts page names none; a monitor of one host has no hosts page.
   */
  private pickDefaultRun(): void {
    const { info, runs } = this.snap;
    if (this.viewRoute.page === 'trends') return;
    if (this.viewRoute.page === 'hosts') {
      if (!info.api_version || info.hosts) return;
      this.navigate({ page: '' }, { replace: true });
    }
    const first = runs[0];
    if (!this.viewRoute.run && first) this.navigate({ run: first.run }, { replace: true });
  }

  private onKey(e: KeyboardEvent): void {
    if (e.key === 'r') {
      e.preventDefault();
      this.pickerOpen = true;
    } else if (e.key === '/') {
      e.preventDefault();
      this.renderRoot.querySelector<HTMLInputElement>('.filter input')?.focus();
    } else if (/^[1-9]$/.test(e.key) && !this.viewRoute.page) {
      const tab = monitorTabs(this.snap.info.panels)[Number(e.key) - 1];
      if (tab) this.navigate({ tab: tab.id });
    }
  }

  /** The index of the selected tab in the tab list, or -1 (a custom view the run does not have). */
  private selectedTab(): number {
    return monitorTabs(this.snap.info.panels).findIndex((t) => t.id === this.viewRoute.tab);
  }

  /** Close the run picker; the focus goes back to the button that opens it when it was in the picker. */
  private closePicker(): void {
    const inside = this.picker?.matches(':focus-within');
    this.pickerOpen = false;
    if (inside) this.runBtn?.focus();
  }

  protected override updated(): void {
    // A monitor that is the page names it, in its language.
    if (this.history === 'url' && this.snap) document.title = this.pageTitle();
    // The click on the run button that opened the picker reaches the document after this: `onOutsideClick` passes it over.
    this.listenOutside(this.isConnected && this.pickerOpen);
    // Tab comes back into the tab list on the selected tab.
    if (this.snap && this.viewRoute) this.tabFocus.set(Math.max(0, this.selectedTab()));
    revealTab(this.renderRoot);
    if (this.main) this.mainScroll.attach(this.main);
    if (this.pendingScroll) {
      // A new place starts at the top; Back, Forward and a reload return to where the reader was.
      if (this.pendingScroll === 'push') this.mainScroll.reset();
      else this.mainScroll.restore();
      this.pendingScroll = null;
    }
    if (this.snap && this.viewRoute) this.mainScroll.update(this.complete());
  }

  /** The page's title: the place first (a run's tab and the run, the trends, the hosts), then the monitor's name; a browser's tab cuts its end. */
  private pageTitle(): string {
    const name = msg(str`${this.snap.info.title} monitor`);
    if (!this.viewRoute) return name;
    return facts(this.placeName(), name);
  }

  /** The place shown, as the page's title names it: a run's tab and the run, the trends, the hosts; '' while no run is picked. */
  private placeName(): string {
    const { viewRoute } = this;
    if (viewRoute.page === 'trends') return trendsTitle();
    if (viewRoute.page === 'hosts') return msg('Hosts');
    if (!viewRoute.run) return '';
    const tab = monitorTabs(this.snap.info.panels).find((t) => t.id === viewRoute.tab)?.label ?? '';
    return facts(tab, viewRoute.run);
  }

  /** Whether all of what the place shows has arrived: the run's replay, the trends asked for, the hosts. */
  private complete(): boolean {
    const { snap, viewRoute } = this;
    if (viewRoute.page === 'hosts') return snap.hosts !== null;
    if (viewRoute.page === 'trends') return !!snap.trends?.data && !snap.trends.loading;
    return snap.run === viewRoute.run && snap.state.ready;
  }

  private setQ(q: string): void {
    this.qDraft = q;
    if (this.qTimer) clearTimeout(this.qTimer);
    this.qTimer = setTimeout(() => {
      this.qTimer = null;
      this.navigate({ q });
    }, Q_DEBOUNCE_MS);
  }

  /** The settings' language choice: switch now, and remember it for the next visit. */
  private pickLocale(locale: Locale): void {
    this.locale = locale;
    void chooseLocale(locale);
  }

  override render() {
    if (!this.snap || !this.viewRoute) return nothing;
    const { snap, viewRoute } = this;
    const acts = liveActivities(snap.state.procs);
    const derived = deriveRun(snap.state.journal, snap.state.plan);
    const keys = this.shortcutScope !== 'off';
    // A page of no run: the trends, or the hosts.
    const noRun = viewRoute.page !== '';
    return html`
      <header class=${noRun ? 'solo' : ''}>
        ${brand(snap.info.title)}
        <button type="button" class="runbtn" title=${keys ? msg('Switch run (r)') : msg('Switch run')} aria-haspopup="dialog" aria-expanded=${this.pickerOpen ? 'true' : 'false'}
          @click=${() => (this.pickerOpen = !this.pickerOpen)}>
          ${this.runButtonLabel(derived)}
          <svg class="chev" viewBox="0 0 12 12" aria-hidden="true"><path d="M2.5 4.5 6 8l3.5-3.5" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" /></svg>
        </button>
        <div class="hdr-right">
          ${/* the overview's timeline draws the running tasks */ viewRoute.tab === 'overview' && !noRun ? nothing : nowLine(this, acts)}
          ${
            snap.info.export
              ? pill({ text: exportedLabel(snap.info.export), tone: 'muted', title: exportTip(snap.info.export) })
              : connection(snap.connected)
          }
          <ca-settings .theme=${this.themes.choice} .system=${this.themes.system} locale=${getLocale()}
            .locales=${this.locales ? allLocales.map((l) => ({ value: l, label: LOCALE_NAMES[l] })) : []}
            .keys=${keys ? this.keyHints(noRun) : []}></ca-settings>
        </div>
        <ca-run-picker .runs=${snap.runs} current=${viewRoute.run} ?open=${this.pickerOpen} ?hub=${!!snap.info.hosts} .hosts=${snap.hosts?.hosts ?? []} page=${viewRoute.page}
          @ca-close=${() => this.closePicker()}></ca-run-picker>
      </header>
      ${this.renderPage(derived, acts.length)}
      <ca-toasts></ca-toasts>
    `;
  }

  /** What the page shows under the header: the hosts, the trends, or the run's tabs and the selected tab's view. */
  private renderPage(derived: RunDerived, busy: number) {
    const { snap, viewRoute } = this;
    switch (viewRoute.page) {
      case 'hosts':
        return html`${this.renderApiError()}<main><ca-hosts .hosts=${snap.hosts}></ca-hosts></main>`;
      case 'trends':
        return html`${this.renderApiError()}<main><ca-trends .view=${snap.trends} days=${viewRoute.days} from=${viewRoute.from} to=${viewRoute.to}
            tz=${viewRoute.tz || browserZone()} group=${viewRoute.group} .groups=${runGroups(snap.runs)} .panels=${snap.info.panels}
            tab=${viewRoute.trendsTab} ?exported=${!!snap.info.export}></ca-trends></main>`;
      default: {
        const tab = this.selectedTab();
        return html`${this.renderTabs(derived, busy)} ${this.renderApiError()}
            <main class=${viewRoute.tab === 'stream' ? 'stream' : ''}
              ><div id="view" class="view" role="tabpanel" aria-labelledby=${tab >= 0 ? tabId(tab) : nothing}
                >${tabView({ snap, viewRoute, derived, q: this.qDraft ?? viewRoute.q, client: this.store.client, baseUrl: this.store.client.baseUrl })}</div></main>`;
      }
    }
  }

  /** The run button's label: the page of no run shown, else the run. */
  private runButtonLabel(derived: RunDerived) {
    switch (this.viewRoute.page) {
      case 'hosts':
        return this.hostsLabel();
      case 'trends':
        return this.trendsLabel();
      default:
        return this.runLabel(derived);
    }
  }

  /**
   * The run button's label for a run: its status dot, its name (on a hub,
   * without the host, which follows it), no report from its host (a hub; before
   * the run's state, which the button may cut), the run's state: running or ended, which the
   * overview says itself (there only a screen reader's). Its counts, time, cost and usage are the
   * overview's figures, and the state's tooltip.
   */
  private runLabel(derived: RunDerived) {
    const { snap, viewRoute } = this;
    const summary = runRow(snap.runs, snap.run);
    const activity = runActivity(summary, !!snap.state.procs?.alive);
    const dot = runTone(activity, summary?.tasks);
    const host = snap.info.hosts ? (summary?.host_id ?? '') : '';
    const mark = runMark(summary);
    return html`<span class="dot" data-tone=${toneAttr(dot)} aria-hidden="true"></span>
      <span class="rn" title=${host ? viewRoute.run : nothing}>${summary && host ? runIdOf(summary) : viewRoute.run || '—'}</span>
      ${host ? html`<span class="hostchip" title=${hostFact(host)}><span class="sr">${hostFact(host)}</span><span aria-hidden="true">${host}</span></span>` : nothing}
      ${activity === 'unresponsive' ? pill({ text: noReportLabel(), tone: 'attention', title: lastReport(hostOf(snap.hosts?.hosts, summary)) }) : nothing}
      ${mark ? pill({ ...mark, tone: 'muted' }) : nothing}
      ${
        summary
          ? html`<span class="rs" ?data-ready=${snap.state.ready}
              title=${[runLine(snap.state, summary, derived), accountsTip(runLineAccounts(snap.state, summary))].filter(Boolean).join('\n\n')}
              >${
                viewRoute.tab === 'overview'
                  ? html`<span class="sr">${runState(summary, !!snap.state.procs?.alive)}</span>`
                  : runState(summary, !!snap.state.procs?.alive)
              }</span>`
          : nothing
      }`;
  }

  /** The run button's label on the trends page: its name, what it shows in its tooltip. */
  private trendsLabel() {
    return html`<span class="dot" data-tone="neutral" aria-hidden="true"></span><span class="rn" title=${trendsTip()}>${trendsTitle()}</span>`;
  }

  /** The run button's label on the hosts page: the hosts in one line, attention while a host has no report. */
  private hostsLabel() {
    const hosts = this.snap.hosts?.hosts ?? [];
    return html`<span class="dot" data-tone=${toneAttr(hosts.some((h) => !h.up) ? 'attention' : 'neutral')} aria-hidden="true"></span>
      <span class="rn">${msg('Hosts')}</span><span class="rs">${hostsLine(hosts)}</span>`;
  }

  /** A request to the API that got no JSON answer: its URL and cause. */
  private renderApiError() {
    const { error } = this.snap;
    return html`<p class="api-error" role="alert">${error ? html`<span class="ic" aria-hidden="true">✕</span> ${apiErrorLine(error)}` : nothing}</p>`;
  }

  private renderTabs(d: RunDerived, busy: number) {
    const { state } = this.snap;
    const { tries } = d.tries;
    const tasks = d.counts;
    // A tab's count is a total: neutral, never coloured by its worst part. Only a count of what is running is.
    const badge = (id: Tab): [string | number, Tone] | null => {
      switch (id) {
        case 'tasks':
          return [tasks.total || '', 'neutral'];
        case 'journal':
          return [tries || '', 'neutral'];
        case 'procs':
          return [state.procs?.alive ? busy || '' : '', 'running'];
        default:
          return null;
      }
    };
    return tabBar(
      monitorTabs(this.snap.info.panels),
      this.viewRoute.tab,
      badge,
      (id) => this.navigate({ tab: id }),
      'view',
      this.renderFilter(d),
    );
  }

  /** The keys that work now and what each does, for the settings; a page of no run has no tabs and no filter. */
  private keyHints(noRun: boolean): KeyHint[] {
    const tabs = Math.min(9, monitorTabs(this.snap.info.panels).length);
    return [
      ...(noRun ? [] : [{ keys: ['1', String(tabs)], does: msg('Tabs') }]),
      { keys: ['r'], does: msg('Runs') },
      ...(noRun ? [] : [{ keys: ['/'], does: msg('Filter') }]),
    ];
  }

  /** What the tasks and the history filter by, at the end of the tab list: a kind and a text; then how many rows they leave. */
  private renderFilter(d: RunDerived) {
    const { viewRoute } = this;
    if (viewRoute.tab !== 'tasks' && viewRoute.tab !== 'journal') return nothing;
    const { kinds } = d;
    return html`<search class="filter">
      <select title=${msg('Kind')} aria-label=${msg('Kind')} @change=${(e: Event) => this.navigate({ kind: (e.target as HTMLSelectElement).value })}>
        <option value="" ?selected=${!viewRoute.kind}>${msg('All kinds')}</option>
        ${kinds.map((k) => html`<option ?selected=${k === viewRoute.kind}>${k}</option>`)}
      </select>
      <input type="search" placeholder=${msg('Filter')} aria-label=${msg('Text filter')} autocomplete="off" autocapitalize="off" spellcheck="false"
        title=${this.shortcutScope !== 'off' ? msg('Text filter (/)') : msg('Text filter')} .value=${this.qDraft ?? viewRoute.q}
        @input=${(e: Event) => this.setQ((e.target as HTMLInputElement).value)} />
      <span class="meta" role="status">${this.shownLine(d)}</span>
    </search>`;
  }

  /** While a filter is on, how many of the tab's rows it shows; the tab's badge counts them all. */
  private shownLine(d: RunDerived): string {
    const { viewRoute } = this;
    const q = this.qDraft ?? viewRoute.q;
    if (viewRoute.tab === 'journal') {
      if (!viewRoute.kind && !q && !viewRoute.stop) return '';
      return shownTriesLine(tryCounts(filterJournal(this.snap.state.journal, viewRoute.kind, viewRoute.stop, q)), d.tries.tries);
    }
    if (!viewRoute.kind && !q) return '';
    return shownTasksLine(filterTasks(d.rows, viewRoute.kind, q).length, d.counts.total);
  }
}

declare global {
  interface HTMLElementTagNameMap {
    'ca-monitor': CaMonitor;
  }
}
