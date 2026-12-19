// The tasks list's columns (`ca-task-table`): a row per task of the run
// (`TaskRow`): its status beside its name, then its attempts, time, tokens and cost.
import { addRow, emptySpend, isPython, runRelative, type JournalRow, type Spend, type TaskOutcome, type TaskRow } from '@contraagent/api';
import type { DataColumn } from '@contraagent/elements/data-table';
import { pill } from '@contraagent/elements/primitives';
import { msg, str } from '@lit/localize';
import { html, nothing } from 'lit';
import { outcomeMark, outcomeTone } from '../lib/tone.js';
import { facts, fmtDur, localTime, tokenCount } from '../words/format.js';
import { costMeaning, costWords, listPriceFact, listPriceTip } from '../words/cost.js';
import { cancelReason } from '../words/cancel.js';
import {
  deferredText,
  deferredTip,
  notStartedCause,
  locksNames,
  locksShort,
  passLabel,
  priorityText,
  priorityTip,
  modelSwitch,
  taskStatusLabel,
  waitCause,
} from '../words/index.js';
import { correctionCount } from './filters.js';

/**
 * A task done after more than one try, in the words of its detail: corrections, a model switch
 * ("Done after 1 correction", "Done after a model switch"); '' for a task done at once. A task
 * done after failed attempts has its own outcome, `recovered`.
 */
function doneAfter(t: TaskRow): string {
  const last = t.tries[t.tries.length - 1];
  if (!last) return '';
  const n = correctionCount(last);
  if (n) return n === 1 ? msg('Done after 1 correction') : msg(str`Done after ${n} corrections`);
  return modelSwitch(last.hops, null, last.skipped_hops) ? msg('Done after a model switch') : '';
}

export interface TaskColumnsContext {
  /** The run id: paths in a cause are shown relative to it. */
  run: string;
  /** The run is running: a task that has not started is waiting; in a run that is over, it did not run. */
  live: boolean;
  /** What happened to each task of the run (`deriveRun(...).outcomes`). */
  outcomes: ReadonlyMap<string, TaskOutcome>;
  /** Every task of the run, filtered or not: a kind and unit with more than one task names each one's pass. */
  all: readonly TaskRow[];
  /** The rows shown: the time bars are relative to their longest. */
  rows: readonly TaskRow[];
  /** The run's journal: tokens and cost per task, over all its attempts. */
  journal: readonly JournalRow[];
}

/** Why a task that never ran did not run (what stopped it, or the earlier tasks it waits for), or why a task was partly done; '' when unknown. */
function cause(t: TaskRow, ctx: TaskColumnsContext): string {
  if (t.outcome === 'not_started') return notStartedCause(t, ctx.outcomes, ctx.run);
  if (t.outcome === 'partial') return runRelative(t.attempts[t.attempts.length - 1]?.reason ?? '', ctx.run);
  if (t.outcome === 'waiting' && t.deferred) return deferredText(t.deferredCause, t.deferred, t.deferredIn, t.deferredBox);
  if (t.outcome === 'waiting') return waitCause(t.waits_for.map((k) => ctx.outcomes.get(k) ?? { kind: k }));
  if (t.outcome === 'cancelled') return cancelReason(t.cancelled, t.cancelledCause);
  return '';
}

/** The columns of the tasks list. */
export function taskColumns(ctx: TaskColumnsContext): DataColumn<TaskRow>[] {
  // A kind and unit with more than one task (a loop's passes): each row names its pass.
  const per = new Map<string, number>();
  for (const t of ctx.all) per.set(`${t.kind}|${t.unit}`, (per.get(`${t.kind}|${t.unit}`) ?? 0) + 1);
  const maxWall = Math.max(1, ...ctx.rows.map((t) => t.wall_s));
  const spend = new Map<string, Spend>();
  for (const r of ctx.journal) addRow(spend.get(r.key) ?? spend.set(r.key, emptySpend()).get(r.key)!, r);
  // A task that has not run (refused, skipped, waiting) has no attempts and no time.
  const ran = (t: TaskRow) => t.tries.length > 0;
  const ended = (t: TaskRow) => t.tries[t.tries.length - 1]?.ts;
  // The day is said where the rows ended on more than one: a run of one day shows the times alone (its day is in the overview).
  const days = new Set(ctx.rows.filter(ran).map((t) => new Date(ended(t) ?? '').toDateString())).size;
  // Tokens and cost: nothing for a task that never ran (its status says so) or a Python task (it has none),
  // '—' for an agent task that reported none.
  const spent = (t: TaskRow, show: (s: Spend) => unknown) => {
    if (!ran(t) || isPython(t)) return nothing;
    const s = spend.get(t.key);
    return s?.reported ? show(s) : html`<span class="jdim">—</span>`;
  };
  return [
    {
      id: 'task',
      header: msg('Task'),
      tip: msg('Kind · unit'),
      width: 'minmax(220px, 1fr)',
      rowHeader: true,
      text: (t) => t.key,
      cell: (t) => {
        const py = isPython(t);
        const pass = t.pass !== null && (per.get(`${t.kind}|${t.unit}`) ?? 0) > 1 ? t.pass : null;
        // Who executes it is its tooltip's: no sign of its own on every row.
        return html`<span class="grow jmono" title=${`${py ? msg('Python task') : msg('Agent task')}\n${t.key}`}>
          ${t.kind}
          ${t.unit ? html`<span class="jdim">· ${t.unit}</span>` : nothing}${pass !== null ? html`<span class="pass">${passLabel(pass)}</span>` : nothing}
          ${t.claims?.length ? html`<span class="jdim also" title=${locksNames(t.claims)}>${locksShort(t.claims)}</span>` : nothing}
          ${t.priority ? html`<span class="jdim also" title=${priorityTip()}>${priorityText(t.priority)}</span>` : nothing}
        </span>`;
      },
    },
    {
      id: 'status',
      header: msg('Status', { id: 'status', desc: 'The status of a task: done, failed, not started' }),
      width: 'minmax(200px, 1.5fr)',
      cell: (t) => {
        const why = cause(t, ctx);
        const tip = t.outcome === 'waiting' && t.deferred ? deferredTip(t.deferredCause) || t.deferred : '';
        // A task done is most of a run: its word recedes, and the marks and colours are for the others.
        // A task done after corrections or a model switch reads as one done after retrying does, which the overview counts with them.
        const after = t.outcome === 'done' ? doneAfter(t) : '';
        const word = after || taskStatusLabel(t.outcome, ctx.live && !t.deferred);
        const shown = after ? 'recovered' : t.outcome;
        const status =
          shown === 'done'
            ? html`<span class="quiet">${word}</span>`
            : pill({ text: word, tone: outcomeTone(shown), mark: outcomeMark(shown), title: t.last_stop });
        return html`${status}${why ? html`<span class="cause" title=${tip || nothing}>${why}</span>` : nothing}`;
      },
    },
    // One attempt is the rule: the count only where there were more.
    {
      id: 'attempts',
      header: msg('Attempts'),
      tip: msg('Attempts that ran'),
      align: 'end',
      width: '64px',
      cell: (t) => (t.tries.length > 1 ? t.tries.length : ''),
    },
    {
      id: 'time',
      header: msg('Time'),
      tip: msg('Summed over all attempts'),
      align: 'end',
      width: '132px',
      cell: (t) =>
        html`<span class="wall">${
          ran(t)
            ? html`${fmtDur(t.wall_s)}<span class="jdur"><i class=${isPython(t) ? '' : 'llm'}
              style="width:${Math.max(4, Math.round((100 * t.wall_s) / maxWall))}%"></i></span>`
            : html`<span class="jdur" style="visibility:hidden"></span>`
        }</span>`,
    },
    {
      id: 'tokens',
      header: msg('Tokens'),
      tip: msg('Input and output, summed over all attempts'),
      align: 'end',
      width: '72px',
      cell: (t) =>
        spent(t, (s) => {
          const cache = facts(msg(str`Cache read ${tokenCount(s.cache_read)}`), msg(str`Cache write ${tokenCount(s.cache_creation)}`));
          return html`<span title=${cache}>${tokenCount(s.input + s.output)}</span>`;
        }),
    },
    {
      id: 'cost',
      header: msg('Cost'),
      tip: costMeaning(),
      align: 'end',
      width: '72px',
      // The cell is narrow: how many sessions reported no cost goes on a line under the cost, the list-price estimate
      // in the tip.
      cell: (t) =>
        spent(t, (s) => {
          const cost = costWords(s.cost, s.unknown);
          const tip = [cost.tip, listPriceFact(s.listPrice), listPriceTip(s.listPrice)].filter(Boolean).join('\n');
          return html`<span title=${tip || nothing}>${cost.value}${cost.rest ? html`<span class="sub">${cost.rest}</span>` : nothing}</span>`;
        }),
    },
    {
      id: 'ended',
      header: msg('Ended'),
      tip: msg('Last attempt ended'),
      align: 'end',
      width: days > 1 ? '128px' : '72px',
      cell: (t) => (ran(t) ? html`<span class="meta">${localTime(ended(t), days > 1)}</span>` : nothing),
    },
  ];
}
