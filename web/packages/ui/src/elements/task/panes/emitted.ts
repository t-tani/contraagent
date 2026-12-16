// The emitted rows pane of `ca-task-view`: the rows the task emitted while it ran, the
// newest first, a column per field of the rows; one table per life when the task ran in
// more than one start of the run, the latest first.
import type { EmittedLife, EmittedRow } from '@contraagent/api';
import { html, nothing, type TemplateResult } from 'lit';
import { facts, localTime } from '../../../words/format.js';
import {
  carriedText,
  carriedTip,
  cutLifeText,
  emittedAtHeader,
  emittedAttemptHeader,
  emittedNumberHeader,
  emittedValueHeader,
  lifeHeading,
  noEmittedRows,
} from '../../../words/emitted.js';
import { goesOn, type TaskContext } from '../context.js';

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

/**
 * The row a session emitted that `r` is, or is a copy of: a row a carry copied names the life it came
 * from (`carried_from`), which holds the row of the same number, itself a copy or not. `r` when the
 * life it names is not among `lives`.
 */
function originOf(r: EmittedRow, lives: ReadonlyMap<number, EmittedLife>): { row: EmittedRow; life: number | null } {
  let row = r;
  let life: number | null = null;
  for (let hops = 0; row.carried_from != null && hops < lives.size; hops++) {
    const from = row.carried_from;
    const found = lives.get(from)?.rows.find((x) => x.seq === row.seq);
    if (!found) break;
    row = found;
    life = from;
  }
  return { row, life: life ?? r.carried_from ?? null };
}

/** A row's time: when a session emitted it, with the date and the session in its tooltip; of a carried row, a mark before it, whose tooltip names the run of the task that emitted it. */
function timeCell(r: EmittedRow, lives: ReadonlyMap<number, EmittedLife>) {
  const { row, life } = originOf(r, lives);
  const mark = life != null ? html`<span class="carried" title=${carriedTip(life)}>${carriedText()}</span>` : nothing;
  return html`<td class="at" title=${facts(localTime(row.at, true), row.session)}>${mark}${localTime(row.at)}</td>`;
}

/** One life's rows, the newest first, each time with its date and the session that emitted the row in its tooltip; on a narrow view each row is a block of its fields, each named. */
function lifeTable(life: EmittedLife, lives: ReadonlyMap<number, EmittedLife>) {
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
          ${timeCell(r, lives)}
        </tr>`,
      )}
    </tbody>
  </table>`;
}

/**
 * The rows the task emitted: the latest life's table, and the earlier lives' under it. Each life
 * has a heading line when there is more than one: which start of the run it was, and that the
 * run stopped before the task ended, if it did; the number of the newest row, at the top, is how
 * many it holds. A single life has that line only when the run stopped in it. A life with no end
 * is not one that stopped while it is the current life of a task still running.
 */
export function emittedPane(c: TaskContext): TemplateResult {
  const lives = [...c.emitted].reverse();
  const last = c.emitted[c.emitted.length - 1];
  const going = goesOn(c);
  const cut = (l: EmittedLife) => !l.ended && !(going && l === last);
  const many = lives.length > 1;
  const byLife = new Map(c.emitted.map((l) => [l.life, l]));
  return html`<div class="emitted">
    ${lives.map(
      (l) => html`<section>
        ${
          many || cut(l)
            ? html`<div class="life">${many ? html`<h4 class="sect-h">${lifeHeading(l.life)}</h4>` : nothing}${cut(l) ? html`<span class="meta cut">${cutLifeText()}</span>` : nothing}</div>`
            : nothing
        }
        ${lifeTable(l, byLife)}
      </section>`,
    )}
  </div>`;
}
