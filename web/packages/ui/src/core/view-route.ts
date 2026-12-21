// Where the monitor is: one typed value, kept in the URL. Pure: parsing and
// formatting only; `view-router.ts` binds it to the browser's history.

export const BUILTIN_TABS = ['overview', 'tasks', 'journal', 'outputs', 'definitions', 'procs', 'stream'] as const;
export type BuiltinTab = (typeof BUILTIN_TABS)[number];
/** A built-in view, or a panel the pipeline registered (`panel:<name>`). */
export type Tab = BuiltinTab | `panel:${string}`;

/** What the task view shows next to (or instead of) the transcript; `life`, what the task sent and was sent in each of its lives, only for a task that emitted rows, asked a question or was sent a notice. */
export const TASK_VIEWS = ['transcript', 'life', 'input', 'output', 'definition'] as const;
export type TaskView = (typeof TASK_VIEWS)[number];

/** A page that is not one run's: `hosts`, the hosts behind a hub's runs; `trends`, the runs of a period. */
export type Page = '' | 'hosts' | 'trends';

/** The lengths of a period the trends page offers, in days, ending today. */
export const TREND_DAYS = [7, 14, 30] as const;

export interface ViewRoute {
  /** '' for a run's views; `hosts` for the hosts (on a hub), with no run. */
  page: Page;
  /** The run; '' until one is picked. */
  run: string;
  tab: Tab;
  /**
   * The task open: beside the view of any run tab (the inspector), or on its own
   * on the stream tab. null: none beside a view; on the stream tab, the latest (`latestTask`).
   */
  key: string | null;
  /** What the task view of the open task shows. */
  view: TaskView;
  /** The round the open task's transcript shows, 1-based (null: follow the latest). */
  round: number | null;
  /** definitions tab: the selected kind (null: the default one). */
  def: string | null;
  /** tasks and journal tabs: only this kind (kept, and out of the URL, while another tab is shown). */
  kind: string;
  /** journal tab: only this stop ('bad': every attempt that did not complete). */
  stop: string;
  /** tasks and journal tabs: a text filter. */
  q: string;
  /** tasks tab: the column the rows are ordered by, `-` before it for the other way ('': the pipeline's order). */
  sort: string;
  /** overview tab: what draws the run's tasks, the timeline (every try on a time axis) or the pipeline graph. */
  chart: OverviewChart;
  /** overview tab: the pipeline graph's layer, its segments joined by `/` ('': the layer the graph opens on). */
  layer: string;
  /** overview tab: the unit highlighted in the pipeline graph. */
  unit: string;
  /** overview tab: what is selected in the pipeline graph's layer (a node, a loop box or a mark; '' for nothing). */
  sel: string;
  /** trends page: the period, the last `days` days (0: the days `from` to `to`, YYYY-MM-DD). */
  days: number;
  from: string;
  to: string;
  /** trends page: the time zone its days are counted in ('': the browser's). */
  tz: string;
  /** trends page: only the runs of this run group. */
  group: string;
  /** trends page: the open tab, a trends panel's `tab` ('': the first, the trends). */
  trendsTab: string;
}

export type ViewRoutePatch = Partial<ViewRoute>;

/** What draws a run's tasks on its overview: the timeline, or the pipeline graph. */
export type OverviewChart = 'timeline' | 'graph';

export const DEFAULT_VIEW_ROUTE: ViewRoute = {
  page: '',
  run: '',
  tab: 'overview',
  key: null,
  view: 'transcript',
  round: null,
  def: null,
  kind: '',
  stop: '',
  q: '',
  sort: '',
  chart: 'timeline',
  layer: '',
  unit: '',
  sel: '',
  days: 14,
  from: '',
  to: '',
  tz: '',
  group: '',
  trendsTab: '',
};

const isTab = (t: string): t is Tab => (BUILTIN_TABS as readonly string[]).includes(t) || /^panel:.+/.test(t);
const isTaskView = (v: string): v is TaskView => (TASK_VIEWS as readonly string[]).includes(v);
const isPage = (p: string): p is Page => p === 'hosts' || p === 'trends';
const isDay = (d: string): boolean => /^\d{4}-\d{2}-\d{2}$/.test(d);

export function parseViewRoute(search: string): ViewRoute {
  const p = new URLSearchParams(search);
  const tab = p.get('tab') ?? '';
  const view = p.get('view') ?? '';
  const round = Number(p.get('round'));
  const named = p.get('page') ?? '';
  const page: Page = isPage(named) ? named : '';
  const from = p.get('from') ?? '';
  const to = p.get('to') ?? '';
  const range = isDay(from) && isDay(to);
  const days = Number(p.get('days'));
  const lastDays = (TREND_DAYS as readonly number[]).includes(days) ? days : DEFAULT_VIEW_ROUTE.days;
  return {
    page,
    // A page of no run names none.
    run: page ? '' : (p.get('run') ?? ''),
    // The trends page's `tab` is its own (`trendsTab`), not a run's.
    tab: page !== 'trends' && isTab(tab) ? tab : 'overview',
    key: p.get('key') || null,
    view: isTaskView(view) ? view : 'transcript',
    round: Number.isInteger(round) && round > 0 ? round : null,
    def: p.get('def') || null,
    kind: p.get('kind') ?? '',
    stop: p.get('stop') ?? '',
    q: p.get('q') ?? '',
    sort: p.get('sort') ?? '',
    chart: p.get('chart') === 'graph' ? 'graph' : 'timeline',
    layer: p.get('layer') ?? '',
    unit: p.get('unit') ?? '',
    sel: p.get('sel') ?? '',
    days: range ? 0 : lastDays,
    from: range ? from : '',
    to: range ? to : '',
    tz: p.get('tz') ?? '',
    group: p.get('group') ?? '',
    trendsTab: page === 'trends' ? (p.get('tab') ?? '') : '',
  };
}

/** The fields of the open task, which every tab of a run names in the URL: the task view beside the tab's view, or on its own. */
const TASK_FIELDS: readonly (keyof ViewRoute)[] = ['key', 'view', 'round'];

/**
 * The fields of a run's view route each tab names in the URL, besides `run`, `tab` and
 * the open task's. The filters of the Tasks and History tabs are kept while another tab
 * is shown (going back finds them), and named in the URL only on their tabs.
 */
const TAB_FIELDS: Partial<Record<Tab, readonly (keyof ViewRoute)[]>> = {
  definitions: ['def'],
  overview: ['chart', 'layer', 'unit', 'sel'],
  tasks: ['kind', 'q', 'sort'],
  journal: ['kind', 'stop', 'q'],
};

/** The query of the trends page: its period, as the last days or as two dates, its time zone, run group and tab. */
function trendsQuery(r: ViewRoute): URLSearchParams {
  const p = new URLSearchParams({ page: 'trends' });
  if (r.days === 0 && r.from && r.to) {
    p.set('from', r.from);
    p.set('to', r.to);
  } else if (r.days !== DEFAULT_VIEW_ROUTE.days) p.set('days', String(r.days));
  if (r.tz) p.set('tz', r.tz);
  if (r.group) p.set('group', r.group);
  if (r.trendsTab) p.set('tab', r.trendsTab);
  return p;
}

/** The query of a run's views: the run, the tab, the fields of that tab (`TAB_FIELDS`) and of the open task that are set and not the default. */
function runQuery(r: ViewRoute): URLSearchParams {
  const p = new URLSearchParams();
  if (r.run) p.set('run', r.run);
  if (r.tab !== 'overview') p.set('tab', r.tab);
  for (const f of [...(TAB_FIELDS[r.tab] ?? []), ...TASK_FIELDS]) {
    const v = r[f];
    if (v != null && v !== '' && v !== DEFAULT_VIEW_ROUTE[f]) p.set(f, String(v));
  }
  return p;
}

/** The query string for a view route: only what differs from the defaults, and only what its tab uses. */
export function formatViewRoute(r: ViewRoute): string {
  if (r.page === 'hosts') return '?page=hosts';
  const s = (r.page === 'trends' ? trendsQuery(r) : runQuery(r)).toString();
  return s ? `?${s}` : '';
}

/** Apply a patch. Leaving a task (another key, run) forgets its view and round; another run forgets every selection. */
export function applyPatch(r: ViewRoute, patch: ViewRoutePatch): ViewRoute {
  const next = { ...r, ...patch };
  if (patch.run !== undefined && patch.run !== r.run) {
    Object.assign(next, { key: null, def: null, round: null, layer: '', unit: '', sel: '', ...patch });
  }
  // A selection belongs to its layer.
  if (patch.layer !== undefined && patch.layer !== r.layer && patch.sel === undefined) next.sel = '';
  if (patch.key !== undefined && patch.key !== r.key) {
    if (patch.view === undefined) next.view = 'transcript';
    if (patch.round === undefined) next.round = null;
  }
  return next;
}

/**
 * Whether going from `a` to `b` is a move to another place (a new history entry,
 * so Back returns) or only a refinement of this one (the entry is replaced, so
 * typing in a filter, highlighting a unit or selecting in the graph does not fill the history).
 */
export function isNewPlace(a: ViewRoute, b: ViewRoute): boolean {
  const place = (r: ViewRoute) => formatViewRoute({ ...r, kind: '', stop: '', q: '', sort: '', unit: '', sel: '' });
  return place(a) !== place(b);
}
