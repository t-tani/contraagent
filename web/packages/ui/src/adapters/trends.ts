// The trends (`/api/trends`) as the typed bodies `ca-panel-body` draws, in the UI's words:
// built from the raw numbers, never from the English `Trends.bodies`.
import type { Trends, TypedPanelBody } from '@contraagent/api';
import { credentialLabel } from '../words/credential.js';
import { factList, fmtDur, tokenCount, usd } from '../words/format.js';
import { costText, costWords, notReportedTip } from '../words/cost.js';
import { CELL_TEXT } from './panel-body.js';
import { accountLabel, windowName } from '../words/quota.js';
import { deferredText } from '../words/rests.js';
import { peakContextLabel, peakContextTip } from '../words/context.js';
import { stopLabel } from '../words/stop.js';
import { safetyPartColumn, safetyPartLabel, safetyStopsLabel, safetyStopTip } from '../words/safety.js';
import { stateCount } from '../words/outcome.js';
import {
  dayLabel,
  modelName,
  doneShare,
  pausedCause,
  perDay,
  restEvent,
  titled,
  trendWords,
  usageLine,
  weekdayLabels,
} from '../words/trends.js';

/** The sections of the trends, one body each, in the order a reader checks them: their key and their body. */
export interface TrendSection {
  id: string;
  body: TypedPanelBody;
  /** The section spans the page's width (a chart over the days, a wide table). */
  wide?: boolean;
}

/**
 * A cost cell of a table: its value the cost reported, which orders the rows and sizes the bar, and its text
 * with how many agent sessions reported none (`costText`).
 */
const costCell = (cost: number | null | undefined, unknown: number | undefined) => ({
  cost: cost ?? null,
  [CELL_TEXT]: { cost: costText(cost, unknown) },
});

/** A cost column, its tooltip saying what `not reported` means when a row has any. */
const costColumn = (w: Words, rows: readonly { cost_unknown?: number }[]) => ({
  id: 'cost',
  label: w.cost,
  align: 'end' as const,
  format: 'usd' as const,
  bar: true,
  ...(rows.some((r) => r.cost_unknown) ? { tip: notReportedTip(true) } : {}),
});

const tokensOf = (t: { input?: number; output?: number; cache_read?: number; cache_creation?: number }): number =>
  (t.input ?? 0) + (t.output ?? 0) + (t.cache_read ?? 0) + (t.cache_creation ?? 0);

/**
 * How an identity is named in the trends: its credential, and its account (`account 3f9c2a`)
 * when that credential was of two accounts in the period (a token replaced), so their lines
 * and rests do not read as one.
 */
function identityNamer(t: Trends): (credential?: string | null, account?: string | null) => string {
  const accounts = new Map<string, Set<string>>();
  for (const x of [...t.quota, ...t.rests]) {
    const credential = x.credential ?? '';
    if (!x.account) continue;
    const seen = accounts.get(credential) ?? new Set<string>();
    seen.add(x.account);
    accounts.set(credential, seen);
  }
  return (credential, account) => {
    const c = credential ?? '';
    const name = credentialLabel(c) || c || '—';
    return account && (accounts.get(c)?.size ?? 0) > 1 ? `${name} | ${accountLabel(account)}` : name;
  };
}

type Words = ReturnType<typeof trendWords>;
type Identity = ReturnType<typeof identityNamer>;

/** Counts by kind in one line: `write 3 | review 1`. */
const byKind = (counts: [string, number][]): string => counts.map(([k, n]) => `${k} ${n}`).join(' | ');

/** Counts by kind, the largest first. */
const largestFirst = (counts: Record<string, number>): [string, number][] => Object.entries(counts).sort((a, b) => b[1] - a[1]);

/** The period's figures: runs, attempts and their share done, cost and its daily mean, tokens, time. */
function totalTiles(t: Trends, w: Words): TrendSection {
  const tot = t.totals;
  const spent = t.daily.filter((d) => Object.keys(d.cost_usd).length).length;
  const cost = costWords(tot.cost_usd, tot.cost_unknown);
  const costFacts = factList(spent && tot.cost_usd != null ? perDay(usd(tot.cost_usd / spent)) : '', cost.rest);
  return {
    id: 'totals',
    wide: true,
    body: {
      type: 'tiles',
      collapsed: false,
      tiles: [
        { id: 'runs', label: w.runs, value: String(tot.runs), sub: [] },
        {
          id: 'attempts',
          label: w.attempts,
          value: String(tot.attempts),
          sub: [
            [
              doneShare(tot.attempts ? `${Math.round((tot.ok / tot.attempts) * 100)}%` : '—'),
              ...(tot.partial ? [stateCount('partial', tot.partial)] : []),
            ],
          ],
        },
        {
          id: 'cost',
          label: w.cost,
          value: cost.value,
          sub: costFacts.length ? [costFacts] : [],
          ...(cost.tip ? { tip: cost.tip } : {}),
        },
        {
          id: 'tokens',
          label: w.tokens,
          value: tokenCount(tokensOf(tot.tokens)),
          sub: [[`${w.input} ${tokenCount(tot.tokens.input)} | ${w.output} ${tokenCount(tot.tokens.output)}`]],
        },
        { id: 'time', label: w.time, value: fmtDur(tot.wall_s), sub: [] },
      ],
    },
  };
}

/** Cost by day, stacked by kind (or group), the most costly first: a magnitude over time, parts of each day's whole. */
function costByDay(t: Trends, w: Words, days: string[]): TrendSection {
  const series = [...new Set(t.daily.flatMap((d) => Object.keys(d.cost_usd)))];
  const byCost = series
    .map((s) => ({ s, total: t.daily.reduce((a, d) => a + (d.cost_usd[s] ?? 0), 0) }))
    .sort((a, b) => b.total - a.total)
    .map((x) => x.s);
  return {
    id: 'cost-by-day',
    wide: true,
    body: {
      type: 'columns',
      collapsed: false,
      title: w.costByDay,
      x: days,
      unit: 'usd',
      stacked: true,
      series: byCost.map((s) => ({ name: s, values: t.daily.map((d) => d.cost_usd[s] ?? null) })),
    },
  };
}

/** Each kind's tasks, the most costly first: agent tasks with their tokens and cost; Python tasks (no model, no cost) in a fold of their own. */
function kindTables(t: Trends, w: Words): TrendSection[] {
  const table = (id: string, title: string, kinds: Trends['kinds'], collapsed: boolean): TrendSection => ({
    id,
    wide: true,
    body: {
      type: 'table',
      collapsed,
      title,
      columns: [
        { id: 'kind', label: w.kind },
        ...(t.kinds.some((k) => k.group && k.group !== k.kind) ? [{ id: 'group', label: w.group }] : []),
        { id: 'tasks', label: w.tasks, align: 'end' as const, format: 'number' as const },
        { id: 'passed', label: w.tasksDone, align: 'end' as const, format: 'pct' as const },
        ...(kinds.some((k) => k.tasks_partial)
          ? [{ id: 'partial', label: w.partial, align: 'end' as const, format: 'number' as const }]
          : []),
        { id: 'attempts', label: w.attempts, align: 'end' as const, format: 'number' as const },
        { id: 'median', label: w.medianTime, align: 'end' as const, format: 'duration' as const },
        { id: 'wall', label: w.totalTime, align: 'end' as const, format: 'duration' as const },
        { id: 'tokens', label: w.tokens, align: 'end' as const, format: 'tokens' as const },
        costColumn(w, kinds),
      ],
      rows: [...kinds]
        .sort((a, b) => (b.cost_usd ?? 0) - (a.cost_usd ?? 0) || b.attempts - a.attempts)
        .map((k) => ({
          kind: k.kind,
          group: k.group,
          tasks: k.tasks,
          passed: k.tasks ? k.tasks_ok / k.tasks : null,
          partial: k.tasks_partial ?? 0,
          attempts: k.attempts,
          median: k.wall_s_median,
          wall: k.wall_s,
          tokens: tokensOf(k.tokens),
          ...costCell(k.cost_usd, k.cost_unknown),
          ...(k.tasks_ok < k.tasks ? { _tone: 'attention' as const } : {}),
        })),
    },
  });
  const agentKinds = t.kinds.filter((k) => k.executor !== 'python');
  const pythonKinds = t.kinds.filter((k) => k.executor === 'python');
  const out: TrendSection[] = [];
  if (agentKinds.length) out.push(table('kinds', w.kinds, agentKinds, false));
  if (pythonKinds.length) out.push(table('python-kinds', titled(w.pythonKinds, pythonKinds.length), pythonKinds, agentKinds.length > 0));
  return out;
}

/** Each model's sessions, calls, tokens, cost and time; null when no model worked. */
function modelTable(t: Trends, w: Words): TrendSection | null {
  if (!t.models.length) return null;
  return {
    id: 'models',
    wide: true,
    body: {
      type: 'table',
      collapsed: false,
      title: w.models,
      columns: [
        { id: 'model', label: w.model },
        { id: 'sessions', label: w.sessions, align: 'end', format: 'number' },
        { id: 'calls', label: w.calls, align: 'end', format: 'number' },
        { id: 'input', label: w.input, align: 'end', format: 'tokens' },
        { id: 'output', label: w.output, align: 'end', format: 'tokens' },
        { id: 'cache_read', label: w.cacheRead, align: 'end', format: 'tokens' },
        { id: 'cache_write', label: w.cacheWrite, align: 'end', format: 'tokens' },
        costColumn(w, t.models),
        { id: 'wall', label: w.time, align: 'end', format: 'duration' },
        ...(t.models.some((m) => m.peak_context != null)
          ? [{ id: 'peak', label: peakContextLabel(), align: 'end' as const, format: 'tokens' as const, tip: peakContextTip() }]
          : []),
      ],
      rows: t.models.map((m) => ({
        model: modelName(m.agent, m.model),
        sessions: m.sessions,
        calls: m.calls,
        input: m.input,
        output: m.output,
        cache_read: m.cache_read,
        cache_write: m.cache_creation,
        ...costCell(m.cost_usd, m.cost_unknown),
        wall: m.wall_s,
        peak: m.peak_context ?? null,
      })),
    },
  };
}

/** The utilization of each identity and window: a level over time, one line each; null when none was read. */
function usageLines(t: Trends, w: Words, days: string[], identity: Identity): TrendSection | null {
  if (!t.quota.length) return null;
  return {
    id: 'usage',
    wide: true,
    body: {
      type: 'lines',
      collapsed: false,
      title: w.usage,
      x: days,
      unit: 'pct',
      series: t.quota.map((q) => ({
        name: usageLine(identity(q.credential, q.account), windowName(q.window)),
        values: q.daily_peak.map((p) => (p == null ? null : p / 100)),
      })),
    },
  };
}

/** The attempts that did not complete, by stop, with their kinds; null when every attempt completed or was skipped. */
function outcomeTable(t: Trends, w: Words): TrendSection | null {
  const bad = t.stops.filter((s) => s.stop !== 'completed' && s.stop !== 'skipped');
  if (!bad.length) return null;
  return {
    id: 'outcomes',
    body: {
      type: 'table',
      collapsed: false,
      title: w.outcomes,
      columns: [
        { id: 'outcome', label: w.outcome },
        { id: 'attempts', label: w.attempts, align: 'end', format: 'number', bar: true },
        { id: 'kinds', label: w.kinds },
      ],
      rows: bad.map((s) => ({
        outcome: stopLabel(s.stop),
        attempts: s.attempts,
        kinds: byKind(largestFirst(s.kinds)),
        _tone: 'failed' as const,
      })),
    },
  };
}

/** The refused tool calls, by tool, with their kinds; null when none was refused. */
function denialTable(t: Trends, w: Words): TrendSection | null {
  if (!t.denials.length) return null;
  return {
    id: 'denials',
    body: {
      type: 'table',
      collapsed: false,
      title: w.denials,
      columns: [
        { id: 'tool', label: w.tool },
        { id: 'count', label: w.toolCalls, align: 'end', format: 'number', bar: true },
        { id: 'kinds', label: w.kinds },
      ],
      rows: t.denials.map((d) => ({ tool: d.tool, count: d.count, kinds: byKind(Object.entries(d.kinds)) })),
    },
  };
}

/** The safety stops, by part and model, with their kinds; null when there was none. */
function safetyStopTable(t: Trends, w: Words): TrendSection | null {
  if (!t.safety_stops.length) return null;
  return {
    id: 'safety-stops',
    body: {
      type: 'table',
      collapsed: false,
      title: safetyStopsLabel(),
      columns: [
        { id: 'part', label: safetyPartColumn(), tip: safetyStopTip() },
        { id: 'model', label: w.model },
        { id: 'count', label: safetyStopsLabel(), align: 'end', format: 'number', bar: true },
        { id: 'kinds', label: w.kinds },
      ],
      rows: t.safety_stops.map((s) => ({
        part: safetyPartLabel(s.part),
        model: s.model || '—',
        count: s.count,
        kinds: byKind(largestFirst(s.kinds)),
      })),
    },
  };
}

/** The deferred tasks, the latest first, each with its cause; a long list folds, its count in its title. Null when none was deferred. */
function deferredTable(t: Trends, w: Words): TrendSection | null {
  if (!t.deferred.length) return null;
  return {
    id: 'deferred',
    body: {
      type: 'table',
      collapsed: t.deferred.length > 20,
      title: titled(w.deferred, t.deferred.length),
      columns: [
        { id: 'when', label: w.when, format: 'datetime' },
        { id: 'task', label: w.task },
        { id: 'cause', label: w.cause },
        { id: 'run', label: w.run },
      ],
      rows: [...t.deferred]
        .sort((a, b) => b.ts.localeCompare(a.ts))
        .map((d) => ({
          when: d.ts,
          task: d.key,
          cause: d.cause === 'rest' ? pausedCause(d.reason) : deferredText({ cause: d.cause }, d.reason),
          run: d.run,
          _tone: 'attention' as const,
        })),
    },
  };
}

/** The rests of the identities, the latest first: when each started or ended; null when there was none. */
function restTable(t: Trends, w: Words, identity: Identity): TrendSection | null {
  if (!t.rests.length) return null;
  return {
    id: 'rests',
    body: {
      type: 'table',
      collapsed: false,
      title: w.rests,
      columns: [
        { id: 'when', label: w.when, format: 'datetime' },
        { id: 'identity', label: w.identity },
        { id: 'event', label: w.event },
        { id: 'run', label: w.run },
      ],
      rows: [...t.rests]
        .sort((a, b) => (b.ts ?? '').localeCompare(a.ts ?? ''))
        .map((r) => ({ when: r.ts, identity: identity(r.credential, r.account), event: restEvent(r.event), run: r.run })),
    },
  };
}

/** When runs start: counts on a weekday × hour grid, one hue light to dark; null when no run started. */
function startHeatmap(t: Trends, w: Words, locale?: string): TrendSection | null {
  if (!t.starts.counts.some((row) => row.some((n) => n > 0))) return null;
  return {
    id: 'starts',
    wide: true,
    body: {
      type: 'heatmap',
      collapsed: false,
      title: w.starts,
      x: t.starts.hours.map((h) => String(h).padStart(2, '0')),
      y: weekdayLabels(locale),
      values: t.starts.counts.map((row) => row.map((n) => n || null)),
      unit: 'number',
    },
  };
}

/** The period's runs, each with its attempts, share done, cost and time. */
function runTable(t: Trends, w: Words): TrendSection {
  return {
    id: 'runs',
    wide: true,
    body: {
      type: 'table',
      collapsed: false,
      title: w.runs,
      columns: [
        { id: 'run', label: w.run },
        { id: 'started', label: w.started, format: 'datetime' },
        { id: 'attempts', label: w.attempts, align: 'end', format: 'number' },
        { id: 'passed', label: w.done, align: 'end', format: 'pct' },
        ...(t.runs.some((r) => r.partial) ? [{ id: 'partial', label: w.partial, align: 'end' as const, format: 'number' as const }] : []),
        costColumn(w, t.runs),
        { id: 'wall', label: w.time, align: 'end', format: 'duration' },
      ],
      rows: t.runs.map((r) => ({
        run: r.run,
        started: r.started_at || null,
        attempts: r.attempts,
        passed: r.attempts ? r.ok / r.attempts : null,
        partial: r.partial ?? 0,
        ...costCell(r.cost_usd, r.cost_unknown),
        wall: r.wall_s,
        ...(r.ok < r.attempts ? { _tone: 'attention' as const } : {}),
      })),
    },
  };
}

/** The trends as sections, in the order a reader checks them; empty when no run worked in the period. */
export function trendSections(t: Trends, locale?: string): TrendSection[] {
  if (!t.totals.runs) return [];
  const w = trendWords();
  const days = t.period.days.map((d) => dayLabel(d, locale));
  const identity = identityNamer(t);
  return [
    totalTiles(t, w),
    costByDay(t, w, days),
    ...kindTables(t, w),
    modelTable(t, w),
    usageLines(t, w, days, identity),
    outcomeTable(t, w),
    denialTable(t, w),
    safetyStopTable(t, w),
    deferredTable(t, w),
    restTable(t, w, identity),
    startHeatmap(t, w, locale),
    runTable(t, w),
  ].filter((s): s is TrendSection => s !== null);
}
