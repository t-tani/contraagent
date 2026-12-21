// What the monitor's search lists: the run's tasks, its views and the pages,
// and the runs.
import { isPython, runIdOf, type Outcome, type RunDerived, type RunSummary } from '@contraagent/api';
import { msg } from '@lit/localize';
import { pipelineOrder } from '../../adapters/filters.js';
import { outcomeTone } from '../../lib/tone.js';
import { kindUnit } from '../../words/format.js';
import { taskStatusLabel } from '../../words/outcome.js';
import { trendsTitle } from '../../words/trends.js';
import type { PaletteItem } from './ca-command-palette.js';
import type { TabInfo } from './tabs.js';

/** The tasks listed before anything is typed, in this order: those that wait for an answer and those that run now. */
const FIRST: readonly Outcome[] = ['asked', 'running'];
/** The outcomes with nothing to report: their word is plain. */
const QUIET: ReadonlySet<Outcome> = new Set<Outcome>(['done', 'recovered', 'skipped', 'cancelled']);
/** The latest runs listed before anything is typed. */
const FIRST_RUNS = 5;

export interface PaletteSource {
  derived: RunDerived;
  /** The run's tabs (`monitorTabs`); the task's own tab is left out. */
  tabs: readonly TabInfo[];
  runs: readonly RunSummary[];
  /** The run shown; '' for none (a page of no run). */
  run: string;
  live: boolean;
  /** A hub: the hosts page, and each run's host. */
  hub: boolean;
}

/** Every item of the search: the run's tasks (those that wait for an answer or run first, then the pipeline's order), its views, the pages, the runs. */
export function paletteItems(s: PaletteSource): PaletteItem[] {
  const tasks: PaletteItem[] = s.run
    ? pipelineOrder(s.derived.rows)
        .map((t, n) => ({ t, n, rank: FIRST.indexOf(t.outcome) }))
        .sort((a, b) => (a.rank < 0 ? 9 : a.rank) - (b.rank < 0 ? 9 : b.rank) || a.n - b.n)
        .map(({ t, rank }) => ({
          id: `task:${t.key}`,
          group: 'tasks',
          label: kindUnit(t),
          sub: taskStatusLabel(t.outcome, s.live),
          ...(QUIET.has(t.outcome) ? {} : { tone: outcomeTone(t.outcome) }),
          code: true,
          first: rank >= 0,
          more: [t.key, t.deferred, ...t.attempts.slice(-1).map((a) => `${a.stop} ${a.reason ?? ''}`)].join(' '),
          action: { open: isPython(t) ? { key: t.key, view: 'output' } : { key: t.key } },
        }))
    : [];
  const view = (id: string, label: string, navigate: PaletteItem['action'], sub = ''): PaletteItem => ({
    id: `view:${id}`,
    group: 'views',
    label,
    sub,
    first: true,
    action: navigate,
  });
  const overview = msg('Overview');
  const views: PaletteItem[] = s.run
    ? s.tabs
        .filter((t) => t.id !== 'stream')
        .flatMap((t) =>
          t.id === 'overview'
            ? [
                view('timeline', msg('Timeline'), { navigate: { page: '', tab: 'overview', chart: 'timeline' } }, overview),
                view('graph', msg('Graph'), { navigate: { page: '', tab: 'overview', chart: 'graph' } }, overview),
              ]
            : [view(t.id, t.label, { navigate: { page: '', tab: t.id } })],
        )
    : [];
  const pages = [
    view('trends', trendsTitle(), { navigate: { page: 'trends', run: '' } }),
    ...(s.hub ? [view('hosts', msg('Hosts'), { navigate: { page: 'hosts', run: '' } })] : []),
  ];
  const runs: PaletteItem[] = s.runs.map((r, n) => ({
    id: `run:${r.run}`,
    group: 'runs',
    label: s.hub ? runIdOf(r) : r.run,
    sub: s.hub ? (r.host_id ?? '') : '',
    code: true,
    first: n < FIRST_RUNS && r.run !== s.run,
    more: r.run_group,
    action: { run: r.run },
  }));
  return [...tasks, ...views, ...pages, ...runs];
}
