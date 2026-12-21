import { deriveRun, isBad, isLaunched, isPython, rowId, type JournalRow, type Plan } from '@contraagent/api';
import '@contraagent/elements/data-table/define';
import { localized, msg } from '@lit/localize';
import { LitElement, css, html, nothing } from 'lit';
import { customElement, property } from 'lit/decorators.js';
import { emit } from '../../core/events.js';
import { stopTone, type Tone } from '../../lib/tone.js';
import { toneAttr } from '@contraagent/elements';
import { markOf } from '@contraagent/elements/primitives';
import { base, meterStyles } from '@contraagent/elements/styles';
import { executorIconStyles } from '../../words/executor.js';
import { tableStrings } from '../../words/table.js';
import { replayedTip } from '../../words/run-line.js';
import { retryTip } from '../../words/attempts.js';
import { correctionTip } from '../../words/contract.js';
import { filterJournal, hadFixup, journalTally, retriedKeys } from '../../adapters/filters.js';
import { journalColumns, shortStop } from '../../adapters/journal-columns.js';

/** The look of the rows and of what their cells draw, inside `<cae-data-table>`. */
const CELLS = [
  meterStyles,
  executorIconStyles,
  css`
    caption { position: absolute; width: 1px; height: 1px; overflow: hidden; clip: rect(0 0 0 0); white-space: nowrap; }
    /* a row of the view's ledger: from its one edge to the other, a line under it, its text the view's room from the edge */
    tr { column-gap: 12px; row-gap: 2px; padding: 7px var(--view-x, 12px); font-size: var(--font-size-xs); }
    th, td { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    tbody [data-col='outcome'], tbody [data-col='agent'], tbody [data-col='tokens'], tbody [data-col='reason'] { white-space: normal; }
    /* a cell takes the size of the one line it draws, so the line sits where it did as the cell itself */
    tbody [data-col='ended'], tbody [data-col='task'] { font-family: var(--mono); font-size: var(--font-size-xs); }
    /* the column names stay at the top of the view while the rows scroll under them: the table is never wider than
       its room (below), so it is not a scroller of its own (a header sticks to the nearest one, the view) */
    table { overflow-x: visible; }
    thead { position: sticky; top: var(--sticky-top, 0px); z-index: 1; }
    thead tr { color: var(--text-muted); background: var(--bg); }
    tbody tr[data-key]:hover { background: var(--card); }
    tbody tr[data-executor='python'] { opacity: 0.85; }
    tbody tr[data-executor='python']:hover, tbody tr[data-executor='python'][data-tone='failed'] { opacity: 1; }
    tbody tr[data-ran='false'] { opacity: 0.8; }
    tbody tr[data-fresh] { animation: rowin 1.6s var(--ease); }
    tr.empty { min-width: 0; }
    tr.empty td { font-size: var(--font-size-xs); }
    .jwhy { color: var(--text-2); overflow-wrap: anywhere; }
    .later { color: var(--status-done); }
    .nw { white-space: nowrap; }
    .unread { color: var(--status-attention); }
    .two { display: flex; flex-direction: column; line-height: 1.35; }
    /* the status mark stays beside its word, the lines under it align with the word */
    .jstop.two { display: grid; grid-template-columns: auto minmax(0, 1fr); align-content: center; }
    .jstop.two > * { grid-column: 2; }
    .jstop.two::before { grid-row: 1; }
    .two .sub { color: var(--text-muted); font-size: var(--font-size-xs); white-space: normal; overflow-wrap: anywhere; }
    /* a figure's second fact (how many sessions reported no cost) is words */
    [data-align='end'] .sub { font-family: var(--sans); }
    [data-col='tokens'] .two > span { white-space: nowrap; }
    .sub .q { color: var(--text-2); font-family: var(--mono); white-space: nowrap; }
    .jstop .sub { font-weight: 400; }
    .cost { font-variant-numeric: tabular-nums; color: var(--text-2); }
    /* a time and its bar on one line, as in the tasks list */
    .wall { display: flex; align-items: center; justify-content: flex-end; gap: 8px; }
    .wall .jdur { width: 40px; margin: 0; flex: none; }
    /* narrower than every column needs: when it ended, the task, how it ended, its cost and its time; a reason on a line
       of its own under them, and none for a row without one; who ran it and its tokens are in the task's own view */
    @container (max-width: 1040px) {
      tr { grid-template-columns: 64px minmax(0, 1.2fr) minmax(0, 1fr) 60px 96px; }
      [data-col='agent'], [data-col='tokens'], [data-col^='x:'], thead [data-col='reason'] { display: none; }
      tbody [data-col='reason'] { grid-column: 2 / -1; }
      tbody [data-col='reason']:has(> .jwhy:empty) { display: none; }
    }
    /* a phone: when it ended, the task in two lines at most and how it ended; the reason under them, across the row; the row says what each is without the column names */
    @container (max-width: 560px) {
      tr { grid-template-columns: 58px minmax(0, 1fr) auto; padding: 7px var(--view-x, 8px); }
      [data-col='agent'], [data-col='tokens'], [data-col='cost'], [data-col='time'], [data-col^='x:'] { display: none; }
      thead { position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%); white-space: nowrap; }
      tbody [data-col='task'] { white-space: normal; overflow-wrap: anywhere; display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 2; line-clamp: 2; }
      tbody [data-col='reason'] { grid-column: 1 / -1; }
      tbody [data-col='reason']:has(> .jwhy:empty) { display: none; }
    }
  `,
];

/**
 * The run's history: every finished attempt, newest first (`journal.jsonl`),
 * with a chip per outcome that filters by it (`ca-filter`). A row opens the
 * task's detail, with a click or with Enter.
 *
 * @fires ca-filter - `{stop}`: a chip was toggled: a stop value, 'fixup' or 'retried' ('' clears)
 * @fires ca-open-task - `{key}`: an attempt's row was opened (its task's key; a Python task with `view: 'output'`)
 */
@customElement('ca-journal-table')
@localized()
export class CaJournalTable extends LitElement {
  static override styles = [
    base,
    css`
      :host { display: block; }
      .jtally { display: flex; flex-wrap: wrap; gap: 8px; padding: 10px var(--view-x, 0px); }
      .jchip { border: 1px solid var(--line); border-radius: var(--radius-md); padding: 3px 11px; font-size: var(--font-size-xs); color: var(--text-muted);
        cursor: pointer; transition: all 0.15s; background: none; }
      .jchip b { color: var(--text); }
      .jchip:hover { border-color: var(--line2); color: var(--text); }
      .jchip.on { background: var(--accent-bg); border-color: var(--accent); color: var(--text); }
      /* a stop's chip: marked by its status (data-mark: done quiet with a ✓, a failure red with a ✕, not started ◌) */
      .jchip[data-tone='failed'], .jchip[data-tone='attention'] { color: var(--tone); border-color: color-mix(in srgb, var(--tone) 40%, transparent); }
    `,
  ];

  @property({ attribute: false }) rows: JournalRow[] = [];
  /** The run's plan: with the rows, why a task did not start, as the tasks list says it. Optional. */
  @property({ attribute: false }) plan: Plan | null = null;
  /** Rows (by `rowId`) that just arrived: they flash once. */
  @property({ attribute: false }) fresh: ReadonlySet<string> = new Set();
  @property() kind = '';
  /** A stop; 'bad' (every attempt that did not complete), 'fixup' (output sent back) or 'retried' (tasks retried after a failed try). */
  @property() stop = '';
  @property() q = '';
  /** The run id: paths inside the run directory are shown relative to it. */
  @property() run = '';
  /** The pipeline's own journal columns (`RunSummary.row_extras`): a column each. */
  @property({ attribute: false }) extras: readonly string[] = [];
  /** The run is a replay that also launched (`mixedReplay`): each attempt played from its recording is marked, and counted in a filter. */
  @property({ type: Boolean, attribute: 'replay-marks' }) replayMarks = false;
  /** The task open beside the table: the row of its latest attempt shown is marked as the current one. */
  @property({ attribute: false }) taskKey: string | null = null;

  /** The counts of the rows, and the rows shown: for the rows (and filter) they were made from. */
  private counts: {
    rows: JournalRow[];
    replayMarks: boolean;
    fixups: number;
    retried: number;
    replayed: number;
    tally: ReturnType<typeof journalTally>;
  } | null = null;
  private shown: { rows: JournalRow[]; kind: string; stop: string; q: string; shown: JournalRow[] } | null = null;

  private open(rows: readonly JournalRow[], id: string): void {
    const e = rows.find((r) => rowId(r) === id);
    if (e) emit(this, 'ca-open-task', isPython(e) ? { key: e.key, view: 'output' } : { key: e.key });
  }

  /** The id of the row of the open task's latest attempt shown; null for none. */
  private currentRow(rows: readonly JournalRow[]): string | null {
    const e = this.taskKey === null ? undefined : rows.find((r) => r.key === this.taskKey);
    return e ? rowId(e) : null;
  }

  override render() {
    const s = this.shown;
    const rows =
      s && s.rows === this.rows && s.kind === this.kind && s.stop === this.stop && s.q === this.q
        ? s.shown
        : filterJournal(this.rows, this.kind, this.stop, this.q).reverse();
    this.shown = { rows: this.rows, kind: this.kind, stop: this.stop, q: this.q, shown: rows };
    if (this.counts?.rows !== this.rows || this.counts.replayMarks !== this.replayMarks) {
      this.counts = {
        rows: this.rows,
        replayMarks: this.replayMarks,
        fixups: this.rows.filter(hadFixup).length,
        retried: retriedKeys(this.rows).size,
        replayed: this.replayMarks ? this.rows.filter((r) => r.replayed).length : 0,
        tally: journalTally(this.rows),
      };
    }
    const { fixups, retried, replayed, tally } = this.counts;
    const chip = (k: string, label: string, n: number, tip: string, tone: Tone = 'neutral') =>
      html`<button type="button" class="jchip ${this.stop === k ? 'on' : ''}" data-tone=${toneAttr(tone)} data-mark=${markOf(tone) ?? nothing}
        aria-pressed=${this.stop === k} title=${tip}
        @click=${() => emit(this, 'ca-filter', { stop: this.stop === k ? '' : k })}>${label} <b>${n}</b></button>`;
    const columns = journalColumns({
      run: this.run,
      outcomes: deriveRun(this.rows, this.plan).outcomes,
      journal: this.rows,
      rows,
      extras: this.extras,
      replayMarks: this.replayMarks,
    });
    return html`<div class="jtally">
        ${tally.map(([k, c]) => chip(k, shortStop(k), c, k, stopTone(k)))}
        ${fixups ? chip('fixup', msg('attempts with corrections'), fixups, correctionTip()) : nothing}
        ${retried ? chip('retried', msg('tasks retried'), retried, retryTip()) : nothing}
        ${replayed ? chip('replayed', msg('attempts replayed'), replayed, replayedTip()) : nothing}
      </div>
      <cae-data-table
        .columns=${columns}
        .rows=${rows}
        .rowKey=${rowId}
        .selected=${this.currentRow(rows)}
        .rowTone=${(e: JournalRow) => (isLaunched(e) && isBad(e) ? 'failed' : undefined)}
        .rowAttrs=${(e: JournalRow) => ({
          'data-executor': isPython(e) ? 'python' : 'agent',
          ...(isLaunched(e) ? {} : { 'data-ran': 'false' }),
          ...(this.fresh.has(rowId(e)) ? { 'data-fresh': '' } : {}),
        })}
        .cellStyles=${CELLS}
        .caption=${msg('History')}
        .strings=${tableStrings(msg('No finished attempts'))}
        @cae-activate=${(e: CustomEvent<{ id: string }>) => this.open(rows, e.detail.id)}
      ></cae-data-table>`;
  }
}

declare global {
  interface HTMLElementTagNameMap {
    'ca-journal-table': CaJournalTable;
  }
}
