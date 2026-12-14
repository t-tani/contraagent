// The emitted rows pane of `ca-task-view`: the rows the task emitted while it ran, the
// newest first, a column per field of the rows; one table per life when the task ran in
// more than one start of the run, the latest first.
import type { EmittedLife, EmittedRow } from '@contraagent/api';
import { html, nothing, type TemplateResult } from 'lit';
import { facts, localTime } from '../../../words/format.js';
import {
  cutLifeText,
  emittedAtHeader,
  emittedAttemptHeader,
  emittedCount,
  emittedNumberHeader,
  emittedValueHeader,
  lifeHeading,
  noEmittedRows,
} from '../../../words/emitted.js';
import { stateOf, type TaskContext } from '../context.js';

const isObject = (v: unknown): v is Record<string, unknown> => !!v && typeof v === 'object' && !Array.isArray(v);

/** The fields of the rows, in the order they first appear; none when a row is not a JSON object (its value is one column). */
function fieldsOf(rows: readonly EmittedRow[]): string[] | null {
  const fields = new Set<string>();
  for (const r of rows) {
    if (!isObject(r.row)) return null;
    for (const k of Object.keys(r.row)) fields.add(k);
  }
  return [...fields];
}

/** A value of a row's field: a string as it is, any other JSON as JSON, cut at three lines with the whole in its tooltip. */
function cell(v: unknown) {
  if (v === undefined) return html`<span class="jdim">—</span>`;
  if (typeof v === 'string') return html`<span class="ev">${v}</span>`;
  const json = JSON.stringify(v);
  return html`<span class="ev jmono" title=${json.length > 80 ? json : nothing}>${json}</span>`;
}

/** One life's rows, the newest first; on a narrow view each row is a block of its fields, each named. */
function lifeTable(life: EmittedLife) {
  const rows = life.rows;
  if (!rows.length) return html`<div class="meta">${noEmittedRows()}</div>`;
  const fields = fieldsOf(rows);
  const attempts = new Set(rows.map((r) => r.attempt)).size > 1;
  const cols = fields ?? [emittedValueHeader()];
  return html`<table class="erows">
    <thead>
      <tr>
        <th class="n"><span aria-hidden="true">#</span><span class="sr">${emittedNumberHeader()}</span></th>
        ${cols.map((f) => html`<th class=${fields ? 'jmono' : ''}>${f}</th>`)}
        ${attempts ? html`<th class="n">${emittedAttemptHeader()}</th>` : nothing}
        <th class="at">${emittedAtHeader()}</th>
      </tr>
    </thead>
    <tbody>
      ${[...rows].reverse().map(
        (r) => html`<tr>
          <td class="n">${r.seq + 1}</td>
          ${
            fields
              ? fields.map((f) => html`<td data-label=${f}>${cell((r.row as Record<string, unknown>)[f])}</td>`)
              : html`<td>${cell(r.row)}</td>`
          }
          ${attempts ? html`<td class="n" data-label=${emittedAttemptHeader()}>${r.attempt + 1}</td>` : nothing}
          <td class="at" title=${localTime(r.at, true)}>${localTime(r.at)}</td>
        </tr>`,
      )}
    </tbody>
  </table>`;
}

/**
 * The rows the task emitted: the latest life's table, and the earlier lives' under it, each
 * with its heading when there is more than one. A life with no end says so, unless it is the
 * current life of a task still running.
 */
export function emittedPane(c: TaskContext): TemplateResult {
  const lives = [...c.emitted].reverse();
  const last = c.emitted[c.emitted.length - 1];
  const going = c.runLive && (stateOf(c) === 'running' || stateOf(c) === 'waiting');
  const cut = (l: EmittedLife) => !l.ended && !(going && l === last);
  if (lives.length === 1 && last) {
    return html`<div class="emitted">${lifeTable(last)}${cut(last) ? html`<div class="meta cut">${cutLifeText()}</div>` : nothing}</div>`;
  }
  return html`<div class="emitted">
    ${lives.map(
      (l) => html`<section>
        <h4 class="sect-h">${lifeHeading(l.life)}<span class="meta">${facts(emittedCount(l.rows.length), cut(l) ? cutLifeText() : '')}</span></h4>
        ${lifeTable(l)}
      </section>`,
    )}
  </div>`;
}
