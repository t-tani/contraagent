import { deriveRun, isPython, type JournalRow, type Plan, type TaskRow } from '@contraagent/api';
import '@contraagent/elements/data-table/define';
import { localized, msg } from '@lit/localize';
import { LitElement, css, html } from 'lit';
import { customElement, property } from 'lit/decorators.js';
import { emit } from '../../core/events.js';
import { base, meterStyles } from '@contraagent/elements/styles';
import { executorIconStyles } from '../../words/executor.js';
import { tableStrings } from '../../words/table.js';
import { TASK_SORTS, filterTasks, sortTasks } from '../../adapters/filters.js';
import { taskColumns } from '../../adapters/task-columns.js';

/** The look of the rows and of what their cells draw, inside `<cae-data-table>`. */
const CELLS = [
  meterStyles,
  executorIconStyles,
  css`
    caption { position: absolute; width: 1px; height: 1px; overflow: hidden; clip: rect(0 0 0 0); white-space: nowrap; }
    /* a task's status stands beside its name and takes the spare width; the numbers sit tight together at the end, right-aligned.
       A row of the view's ledger: from its one edge to the other, a line under it, its text the view's room from the edge. */
    tr { column-gap: 20px; padding: 7px var(--view-x, 12px); align-items: baseline; }
    tbody tr { transition: background 0.15s; }
    thead tr { align-items: end; white-space: nowrap; padding: 8px var(--view-x, 12px); }
    .wall { display: flex; align-items: center; justify-content: flex-end; gap: 8px; }
    .wall .jdur { width: 56px; margin: 0; flex: none; }
    .grow { display: flex; align-items: center; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    .grow .jdim { margin-left: 8px; }
    .pass { margin-left: 8px; font-size: var(--font-size-xs); color: var(--text-muted); font-family: var(--sans); }
    .cause { display: block; font-size: var(--font-size-xs); color: var(--text-muted); margin-top: 2px; white-space: normal; overflow-wrap: anywhere; }
    /* a second fact of a figure, on a line under it: how many sessions reported no cost */
    .sub { display: block; font-family: var(--sans); font-size: var(--font-size-xs); color: var(--text-muted); white-space: normal; }
    /* a narrow table (its container is <cae-data-table>): the task, its status and its time */
    @container (max-width: 760px) {
      tr { grid-template-columns: minmax(0, 1fr) minmax(0, 1fr) 90px; }
      [data-col='attempts'], [data-col='tokens'], [data-col='cost'], [data-col='ended'] { display: none; }
    }
    /* a phone: the same three tracks in every row, so the times and the statuses line up; a status with a cause takes a line
       of its own under the task, which takes two lines rather than be cut; the row says what each is without the column names */
    @container (max-width: 480px) {
      tr { grid-template-columns: minmax(0, 1fr) 8em 3.5em; column-gap: 10px; padding: 7px var(--view-x, 8px); }
      [data-col='status'] .pill { white-space: normal; }
      thead { position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%); white-space: nowrap; }
      tbody tr:has(.cause) [data-col='status'] { grid-column: 1 / -1; grid-row: 2; }
      tbody tr:has(.cause) [data-col='time'] { grid-column: 3; }
      .grow .also { display: none; }
      .wall .jdur { display: none; }
      .grow { display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 2; line-clamp: 2; white-space: normal; overflow-wrap: anywhere; }
      .grow .jdim { margin-left: 4px; }
    }
  `,
];

/**
 * Every task of the run, one row each (`deriveRun(...).rows`: the plan joined with the
 * journal, so a task that never ran is a row too): what happened to it, its
 * attempts, time, tokens and cost, in the pipeline's order under their kinds, or by a
 * column the reader picks (`sort`). A row opens the task's detail (`ca-open-task`),
 * with a click or with Enter.
 *
 * @fires ca-open-task - `{key}`: a task's row was opened (its key; a Python task with `view: 'output'`)
 * @fires ca-filter - `{sort}`: a column's header was clicked: the rows by that column, or by the pipeline's order (the Task column)
 */
@customElement('ca-task-table')
@localized()
export class CaTaskTable extends LitElement {
  static override styles = [base, css`:host { display: block; }`];

  /** The run's journal and plan: the tasks are the plan's, what happened to them the journal's. */
  @property({ attribute: false }) journal: JournalRow[] = [];
  @property({ attribute: false }) plan: Plan | null = null;
  /** Only this kind ('' for all). */
  @property() kind = '';
  /** A text filter over the kind, unit, key and last stop. */
  @property() q = '';
  /** The column the rows are ordered by, `-` before it for the other way; '' the pipeline's order (`sortTasks`). */
  @property() sort = '';
  /** The run is running: a task that has not started is waiting; in a run that is over, it did not run. */
  @property({ type: Boolean }) live = false;
  /** The run id: paths in a cause are shown relative to it. */
  @property() run = '';
  /** The task open beside the table: its row is marked as the current one. */
  @property({ attribute: false }) taskKey: string | null = null;

  /** The rows shown, for the rows, kind and text they were filtered and sorted from. */
  private shown: { all: readonly TaskRow[]; kind: string; q: string; sort: string; rows: TaskRow[] } | null = null;

  private open(rows: readonly TaskRow[], key: string): void {
    const t = rows.find((r) => r.key === key);
    // A Python task has no transcript, but its detail shows what it was given and what it left.
    if (t) emit(this, 'ca-open-task', isPython(t) ? { key, view: 'output' } : { key });
  }

  override render() {
    const d = this.plan ? deriveRun(this.journal, this.plan) : null;
    const all = d?.rows ?? [];
    const had = this.shown;
    const rows =
      had && had.all === all && had.kind === this.kind && had.q === this.q && had.sort === this.sort
        ? had.rows
        : sortTasks(filterTasks(all, this.kind, this.q), this.sort);
    this.shown = { all, kind: this.kind, q: this.q, sort: this.sort, rows };
    if (!rows.length) return html`<div class="blank">${all.length ? msg('No tasks match the filter') : msg('No tasks')}</div>`;
    const columns = taskColumns({
      run: this.run,
      live: this.live,
      outcomes: d?.outcomes ?? new Map(),
      all,
      rows,
      journal: this.journal,
    }).map((c) => (TASK_SORTS.includes(c.id) ? { ...c, sortable: true } : c));
    const desc = this.sort.startsWith('-');
    const by = (desc ? this.sort.slice(1) : this.sort) || 'task';
    return html`<cae-data-table
      .columns=${columns}
      .rows=${rows}
      .rowKey=${(t: TaskRow) => t.key}
      .selected=${this.taskKey}
      .sort=${{ id: by, direction: desc ? 'desc' : 'asc' }}
      .rowTone=${(t: TaskRow) => (t.outcome === 'running' ? 'running' : undefined)}
      .rowAttrs=${(t: TaskRow) => ({ 'data-executor': isPython(t) ? 'python' : 'agent' })}
      .cellStyles=${CELLS}
      .caption=${msg('Tasks', { id: 'tab-tasks', desc: 'Tab: the list of tasks' })}
      .strings=${tableStrings(msg('No tasks'))}
      @cae-activate=${(e: CustomEvent<{ id: string }>) => this.open(rows, e.detail.id)}
      @cae-sort=${(e: CustomEvent<{ id: string; direction: 'asc' | 'desc' }>) => {
        e.stopPropagation();
        const { id, direction } = e.detail;
        emit(this, 'ca-filter', { sort: id === 'task' && direction === 'asc' ? '' : `${direction === 'desc' ? '-' : ''}${id}` });
      }}
    ></cae-data-table>`;
  }
}

declare global {
  interface HTMLElementTagNameMap {
    'ca-task-table': CaTaskTable;
  }
}
