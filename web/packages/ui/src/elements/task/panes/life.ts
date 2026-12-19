// The life view of `ca-task-view`: what the task sent and was sent in one life (the task in one
// start of the run), in one column in the order sent. The rows it emitted fill a table, a column
// per field; each question it asked, with its answer, and each notice sent to it, with what
// became of it, takes a row of the table as wide as the fields. One life at a time: the latest,
// or the one the reader chose among them.
import type { EmittedLife, EmittedRow, TaskAnswer, TaskAsk, TaskNotice } from '@contraagent/api';
import '@contraagent/elements/segmented/define';
import { html, nothing, type TemplateResult } from 'lit';
import { facts, localTime } from '../../../words/format.js';
import { answerHandedText, answerLabel, noValueText, questionNumber, questionsCount } from '../../../words/asks.js';
import {
  carriedText,
  carriedTip,
  charactersText,
  cutLifeText,
  emittedAttemptHeader,
  emittedNumberHeader,
  emittedRowsCount,
  emittedValueHeader,
  handedMore,
  handedText,
  lifeHeading,
  noEmittedRows,
  noticeIdText,
  noticeIdTip,
  noticesCount,
  notHandedText,
  refusedText,
  refusedTip,
  senderText,
  senderTip,
} from '../../../words/emitted.js';
import { lifeChoiceLabel, noticeLabel, sentAtHeader } from '../../../words/life.js';
import { outcomeLabel } from '../../../words/outcome.js';
import { goesOn, type TaskContext } from '../context.js';

/** One item of a life, as the task sent it or was sent it. */
export type LifeItem = { row: EmittedRow } | { ask: TaskAsk } | { notice: TaskNotice };

/** One life of the task: its rows (and its end, of a task whose kind emits rows), its questions, its notices, and all of them in order. */
export interface Life {
  life: number;
  /** Its rows in the emitted rows log, with whether the life ended there; undefined when the log holds no such life. */
  emitted: EmittedLife | undefined;
  asks: readonly TaskAsk[];
  notices: readonly TaskNotice[];
  /** Every row, question and notice, in the order sent (`inOrder`). */
  items: readonly LifeItem[];
}

/**
 * The rows, the questions and the notices of one life in the order they were sent: the rows and
 * the questions as the task sent them (a question after the rows its `after` counts), and each
 * notice before the first of those sent after it. Two logs hold them, and only their times say
 * which came first between them; a notice sent in the same second as a row or a question comes
 * after it.
 */
export function inOrder(rows: readonly EmittedRow[], asks: readonly TaskAsk[], notices: readonly TaskNotice[]): LifeItem[] {
  const sent: LifeItem[] = [];
  let r = 0;
  for (const ask of [...asks].sort((a, b) => a.number - b.number)) {
    for (; r < rows.length && r < ask.after; r++) sent.push({ row: rows[r]! });
    sent.push({ ask });
  }
  for (; r < rows.length; r++) sent.push({ row: rows[r]! });
  const out: LifeItem[] = [];
  let n = 0;
  for (const item of sent) {
    const at = 'row' in item ? item.row.at : 'ask' in item ? item.ask.at : '';
    for (; n < notices.length && !!at && !!notices[n]!.at && notices[n]!.at < at; n++) out.push({ notice: notices[n]! });
    out.push(item);
  }
  for (; n < notices.length; n++) out.push({ notice: notices[n]! });
  return out;
}

/** The task's lives, in the order of their numbers: each that holds rows (or began in the emitted rows log), questions or notices. */
export function livesOf(emitted: readonly EmittedLife[], asks: readonly TaskAsk[], notices: readonly TaskNotice[]): Life[] {
  const numbers = [...new Set([...emitted.map((l) => l.life), ...asks.map((q) => q.life), ...notices.map((n) => n.life)])];
  return numbers
    .sort((a, b) => a - b)
    .map((life) => {
      const own = emitted.find((l) => l.life === life);
      const lifeAsks = asks.filter((q) => q.life === life);
      const lifeNotices = notices.filter((n) => n.life === life);
      return { life, emitted: own, asks: lifeAsks, notices: lifeNotices, items: inOrder(own?.rows ?? [], lifeAsks, lifeNotices) };
    });
}

/** How many items the task's lives hold together: the count on the view's tab. */
export const itemCount = (lives: readonly Life[]): number => lives.reduce((sum, l) => sum + l.items.length, 0);

const isObject = (v: unknown): v is Record<string, unknown> => !!v && typeof v === 'object' && !Array.isArray(v);

/** The fields of the rows, in the order they first appear; null when a row is not a JSON object (its value is one column). */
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

/** A JSON value of a question or an answer: on one line, two lines at most, the whole laid out in its tooltip. */
const jsonText = (v: unknown, cls = '') =>
  html`<span class="ev jmono ${cls}" title=${JSON.stringify(v, null, 2)}>${JSON.stringify(v)}</span>`;

/** A state in words after its mark, the mark hidden from a screen reader and in the state's colour. */
const marked = (state: string, mark: string, words: string, tip = '', cls = 'st') =>
  html`<span class=${cls} data-state=${state} title=${tip || nothing}><span class="mk" aria-hidden="true">${mark}</span> ${words}</span>`;

/**
 * The row a session emitted that `r` is, or is a copy of: a row a carry copied names the life it came
 * from (`carried_from`), which holds the row of the same number, itself a copy or not. `r` when the
 * life it names is not among `lives`.
 */
function originOf(r: EmittedRow, lives: ReadonlyMap<number, Life>): { row: EmittedRow; life: number | null } {
  let row = r;
  let life: number | null = null;
  for (let hops = 0; row.carried_from != null && hops < lives.size; hops++) {
    const from = row.carried_from;
    const found = lives.get(from)?.emitted?.rows.find((x) => x.seq === row.seq);
    if (!found) break;
    row = found;
    life = from;
  }
  return { row, life: life ?? r.carried_from ?? null };
}

/** What the rows of the life view's table render from. */
interface Shown {
  lives: ReadonlyMap<number, Life>;
  /** A life's name: `First run`, `Resumed run`, numbered when the task has several resumed lives. */
  heading: (life: number) => string;
  /** The life goes on: the task runs, waits or is queued in it in a live run. */
  open: boolean;
  /** The table's columns: the rows' fields (null: one column of their values), and whether it shows the numbers and the attempts. */
  fields: string[] | null;
  numbered: boolean;
  attempts: boolean;
}

/** A row's time: when a session emitted it, with the date and the session in its tooltip; of a carried row, a mark before it, whose tooltip names the life that emitted it. */
function timeCell(s: Shown, r: EmittedRow) {
  const { row, life } = originOf(r, s.lives);
  const mark = life != null ? html`<span class="carried" title=${carriedTip(s.heading(life))}>${carriedText()}</span>` : nothing;
  return html`<td class="at" title=${facts(localTime(row.at, true), row.session)}>${mark}${localTime(row.at)}</td>`;
}

function rowLine(s: Shown, r: EmittedRow) {
  return html`<tr data-item="row">
    ${s.numbered ? html`<td class="n">${r.seq + 1}</td>` : nothing}
    ${
      s.fields
        ? s.fields.map((f) => html`<td data-label=${f}>${cell((r.row as Record<string, unknown>)[f])}</td>`)
        : html`<td>${cell(r.row)}</td>`
    }
    ${s.attempts ? html`<td class="n" data-label=${emittedAttemptHeader()}>${r.attempt + 1}</td>` : nothing}
    ${timeCell(s, r)}
  </tr>`;
}

/** A question's or a notice's row: its block as wide as the fields, its attempt, if any, and when it was sent. */
function itemLine(s: Shown, item: 'ask' | 'notice', state: string, block: TemplateResult, attempt: number | null, at: string, tip: string) {
  return html`<tr data-item=${item} data-state=${state}>
    ${s.numbered ? html`<td class="n"></td>` : nothing}
    <td class="item" colspan=${Math.max(1, s.fields?.length ?? 1)}>${block}</td>
    ${s.attempts ? (attempt === null ? html`<td class="n"></td>` : html`<td class="n" data-label=${emittedAttemptHeader()}>${attempt + 1}</td>`) : nothing}
    <td class="at" title=${tip || nothing}>${localTime(at)}</td>
  </tr>`;
}

/** The answer: its JSON, why the run sent it with no value, that the question waits for one while its life goes on, or none (`—`). */
function answerValue(a: TaskAnswer | null | undefined, open: boolean) {
  if (!a) return open ? marked('asked', '◌', outcomeLabel('asked')) : html`<span class="jdim">—</span>`;
  if (a.no_value) return html`<span class="jdim" title=${a.no_value}>${noValueText(a.no_value)}</span>`;
  return jsonText(a.value, a.refused ? 'refused' : '');
}

/** Whether a session was handed the answer: handed (`+1` for each other session; the tooltip a line per session, when and which), not yet, never, or that it was not sent. */
function answerHanding(a: TaskAnswer | null | undefined, open: boolean) {
  if (!a) return nothing;
  if (a.refused) return marked('refused', '✕', refusedText(a.refused));
  const handed = a.handed ?? [];
  if (!handed.length) return marked('waiting', '◌', notHandedText(open));
  const more = handed.length > 1 ? ` ${handedMore(handed.length - 1)}` : '';
  return marked('handed', '✓', answerHandedText() + more, handed.map((h) => facts(localTime(h.at, true), h.session)).join('\n'));
}

function askLine(s: Shown, q: TaskAsk) {
  const block = html`<div class="l1"><span class="lbl">${questionNumber(q.number + 1)}</span> ${jsonText(q.question)}</div>
    <div class="l2"><span><span class="lbl">${answerLabel()}</span> ${answerValue(q.answer, s.open)}</span> ${answerHanding(q.answer, s.open)}</div>`;
  return itemLine(s, 'ask', q.answer ? 'answered' : 'asked', block, q.attempt, q.at, facts(localTime(q.at, true), q.session));
}

/** Whether a notice: handed to a session (`handed`), not sent (`refused`), or not handed (`waiting`). */
const stateOfNotice = (n: TaskNotice): 'handed' | 'refused' | 'waiting' =>
  n.refused ? 'refused' : n.handed?.length ? 'handed' : 'waiting';

/**
 * What became of a notice, after its mark: where the first session was handed it (`+1` for each other
 * session; the tooltip a line per session: when, where, which), why it was not sent, or that no session
 * was handed it, yet while its life goes on and, of flow code's, its outcome is not decided.
 */
function noticeOutcome(s: Shown, n: TaskNotice) {
  const state = stateOfNotice(n);
  if (n.refused) {
    const cut = n.length !== null && n.length !== undefined ? charactersText(n.length) : '';
    return marked(state, '✕', cut ? `${refusedText(n.refused)} (${cut})` : refusedText(n.refused), refusedTip(n.refused), 'st nout');
  }
  const handed = n.handed ?? [];
  const first = handed[0];
  if (first) {
    const more = handed.length > 1 ? ` ${handedMore(handed.length - 1)}` : '';
    const tip = handed.map((h) => facts(localTime(h.at, true), handedText(h.point), h.session)).join('\n');
    return marked(state, '✓', handedText(first.point) + more, tip, 'st nout');
  }
  const decided = n.outcome !== null && n.outcome !== undefined;
  return marked(state, '◌', notHandedText(!decided && s.open), '', 'st nout');
}

function noticeLine(s: Shown, n: TaskNotice) {
  const id = typeof n.id === 'string' ? html`<span class="nid" title=${noticeIdTip()}>${noticeIdText(n.id)}</span>` : nothing;
  const block = html`<div class="l1"><span class="lbl">${noticeLabel()}</span> <span class="ntext" title=${n.text}>${n.text}${n.refused === 'long' ? '…' : ''}</span></div>
    <div class="l2"><span class="nfrom" title=${senderTip(n.sender)}>${senderText(n.sender)}</span> ${id} ${noticeOutcome(s, n)}</div>`;
  return itemLine(s, 'notice', stateOfNotice(n), block, null, n.at, localTime(n.at, true));
}

/** The counts of a life, by what it holds: `3 emitted rows  1 question  2 notices`. */
function counts(life: Life): string[] {
  const rows = life.emitted?.rows.length ?? 0;
  return [
    rows ? emittedRowsCount(rows) : '',
    life.asks.length ? questionsCount(life.asks.length) : '',
    life.notices.length ? noticesCount(life.notices.length) : '',
  ].filter(Boolean);
}

/**
 * The life view: a line with the choice of the life when the task has several, the counts of the life
 * shown, and that the run stopped before the task ended in it, if it did (not while it is the current
 * life of a task that goes on); then its items, the oldest first. `shown` is the life the reader chose,
 * the latest when null or not among them; `choose` is called with the life the reader chooses.
 */
export function lifePane(c: TaskContext, all: readonly Life[], shown: number | null, choose: (life: number) => void): TemplateResult {
  const last = all[all.length - 1];
  if (!last) return html`<div class="meta">${noEmittedRows()}</div>`;
  const life = all.find((l) => l.life === shown) ?? last;
  const numbered = all.filter((l) => l.life > 0).length > 1;
  const heading = (n: number) => lifeHeading(n, numbered);
  const going = goesOn(c);
  const open = going && life === last;
  const cut = !!life.emitted && !life.emitted.ended && !open;
  const rows = life.emitted?.rows ?? [];
  const s: Shown = {
    lives: new Map(all.map((l) => [l.life, l])),
    heading,
    open,
    fields: rows.length ? fieldsOf(rows) : [],
    numbered: rows.length > 0,
    attempts: new Set([...rows.map((r) => r.attempt), ...life.asks.map((q) => q.attempt)]).size > 1,
  };
  const cols = s.fields ?? [emittedValueHeader()];
  const choice =
    all.length > 1
      ? html`<cae-segmented label=${lifeChoiceLabel()} .value=${String(life.life)}
          .options=${all.map((l) => ({ value: String(l.life), label: heading(l.life) }))}
          @cae-change=${(e: CustomEvent<{ value: string }>) => choose(Number(e.detail.value))}></cae-segmented>`
      : nothing;
  const line = [...counts(life), cut ? cutLifeText() : ''].filter(Boolean);
  return html`<div class="lifeview">
    <div class="life">${choice}${line.map((f, i) => html`<span class=${i === line.length - 1 && cut ? 'meta cut' : 'meta'}>${f}</span>`)}</div>
    ${
      life.items.length
        ? html`<table class="erows">
            ${
              s.numbered || s.attempts
                ? html`<thead>
                    <tr>
                      ${s.numbered ? html`<th class="n"><span aria-hidden="true">#</span><span class="sr">${emittedNumberHeader()}</span></th>` : nothing}
                      ${s.numbered ? cols.map((f) => html`<th class=${s.fields ? 'jmono' : ''}>${f}</th>`) : html`<th></th>`}
                      ${s.attempts ? html`<th class="n">${emittedAttemptHeader()}</th>` : nothing}
                      <th class="at">${sentAtHeader()}</th>
                    </tr>
                  </thead>`
                : nothing
            }
            <tbody>
              ${life.items.map((item) => ('row' in item ? rowLine(s, item.row) : 'ask' in item ? askLine(s, item.ask) : noticeLine(s, item.notice)))}
            </tbody>
          </table>`
        : html`<div class="meta">${noEmittedRows()}</div>`
    }
  </div>`;
}
