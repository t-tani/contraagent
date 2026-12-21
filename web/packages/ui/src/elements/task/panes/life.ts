// The life view of `ca-task-view`: what the task sent and was sent in one life (the task in one
// start of the run), in one column in the order sent. The rows it emitted fill a table, a column
// per field; each question it asked, with its answer, and each notice sent to it, with what
// became of it, takes a row of the table as wide as the fields. One life at a time: the latest,
// or the one the reader chose among them. Live, what arrives is tinted for a moment, and a
// question that waits for its answer is marked until the answer comes.
import type { EmittedLife, EmittedRow, TaskAnswer, TaskAsk, TaskNotice } from '@contraagent/api';
import '@contraagent/elements/segmented/define';
import { msg } from '@lit/localize';
import { html, nothing, type ReactiveController, type ReactiveControllerHost, type TemplateResult } from 'lit';
import { repeat } from 'lit/directives/repeat.js';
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

/** One item of a life, as the task sent it or was sent it, and its key in its life: `r<seq>`, `q<number>`, `n<place among the notices>`. */
export type LifeItem = ({ row: EmittedRow } | { ask: TaskAsk } | { notice: TaskNotice }) & { key: string };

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
  const row = (r: EmittedRow): LifeItem => ({ row: r, key: `r${r.seq}` });
  const notice = (n: number): LifeItem => ({ notice: notices[n]!, key: `n${n}` });
  let r = 0;
  for (const ask of [...asks].sort((a, b) => a.number - b.number)) {
    for (; r < rows.length && r < ask.after; r++) sent.push(row(rows[r]!));
    sent.push({ ask, key: `q${ask.number}` });
  }
  for (; r < rows.length; r++) sent.push(row(rows[r]!));
  const out: LifeItem[] = [];
  let n = 0;
  for (const item of sent) {
    const at = 'row' in item ? item.row.at : 'ask' in item ? item.ask.at : '';
    for (; n < notices.length && !!at && !!notices[n]!.at && notices[n]!.at < at; n++) out.push(notice(n));
    out.push(item);
  }
  for (; n < notices.length; n++) out.push(notice(n));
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

/** The life shown: the one the reader chose (`shown`), else the latest; undefined for a task with none. */
export const shownLife = (all: readonly Life[], shown: number | null): Life | undefined =>
  all.find((l) => l.life === shown) ?? all[all.length - 1];

/** A question of the task's latest life waits for its answer now: it has none, and the task goes on (`goesOn`). */
export const waitsForAnswer = (all: readonly Life[], going: boolean): boolean =>
  going && !!all[all.length - 1]?.asks.some((q) => !q.answer);

/** How long an item that just arrived stays tinted: about the length of the `rowin` fade. */
const FRESH_MS = 1400;

/** What arrived of a life, each by its key in the task: each item, and each answer to a question. */
const arrivals = (l: Life): string[] =>
  l.items.flatMap((i) => {
    const k = `${l.life}:${i.key}`;
    return 'ask' in i && i.ask.answer ? [k, `${k}a`] : [k];
  });

/**
 * What the life view keeps between the renders of one task: what of its lives it has seen, so
 * that what arrives later is tinted for a moment (never what the first render shows); the JSON
 * values the reader opened; and the value copied last, for a moment.
 */
export class LifeState implements ReactiveController {
  /** The arrivals seen so far; null before the task's first lives. */
  private seen: ReadonlySet<string> | null = null;
  /** The arrivals tinted now, and until when. */
  private readonly fresh = new Map<string, number>();
  private freshTimer: ReturnType<typeof setTimeout> | undefined;
  private readonly opened = new Set<string>();
  /** The value copied last, and whether the browser copied it; null once the moment passed. */
  copied: { key: string; done: boolean } | null = null;
  private copiedTimer: ReturnType<typeof setTimeout> | undefined;

  constructor(private readonly host: ReactiveControllerHost) {
    host.addController(this);
  }

  /** Another task: nothing seen, open or copied. */
  reset(): void {
    this.seen = null;
    this.fresh.clear();
    this.opened.clear();
    this.copied = null;
  }

  /** Takes the task's lives as they are now; true when something arrived since the last time, never the first time. */
  take(lives: readonly Life[]): boolean {
    const now = new Set(lives.flatMap(arrivals));
    const before = this.seen;
    this.seen = now;
    if (!before) return false;
    const until = Date.now() + FRESH_MS;
    let arrived = false;
    for (const k of now) {
      if (before.has(k)) continue;
      this.fresh.set(k, until);
      arrived = true;
    }
    if (arrived) this.schedule();
    return arrived;
  }

  /** `item` of `life` arrived a moment ago, or the answer to it did. */
  isFresh(life: number, item: LifeItem): boolean {
    const k = `${life}:${item.key}`;
    return this.fresh.has(k) || this.fresh.has(`${k}a`);
  }

  /** The value `key` is open. */
  isOpen(key: string): boolean {
    return this.opened.has(key);
  }

  toggle(key: string): void {
    if (!this.opened.delete(key)) this.opened.add(key);
    this.host.requestUpdate();
  }

  /** Copies `text`, the value `key`, and shows for a moment whether the browser did. */
  async copy(key: string, text: string): Promise<void> {
    let done = true;
    try {
      // No clipboard on a page that is not served over https or from this machine: the read of `clipboard` throws.
      await navigator.clipboard.writeText(text);
    } catch {
      done = false;
    }
    this.copied = { key, done };
    clearTimeout(this.copiedTimer);
    this.copiedTimer = setTimeout(
      () => {
        this.copied = null;
        this.host.requestUpdate();
      },
      done ? 1500 : 4000,
    );
    this.host.requestUpdate();
  }

  hostDisconnected(): void {
    clearTimeout(this.freshTimer);
    clearTimeout(this.copiedTimer);
    this.fresh.clear();
    this.copied = null;
  }

  /** Ends each tint once its moment passed, the earliest first. */
  private schedule(): void {
    clearTimeout(this.freshTimer);
    if (!this.fresh.size) return;
    const next = Math.min(...this.fresh.values());
    this.freshTimer = setTimeout(
      () => {
        const now = Date.now();
        for (const [k, until] of this.fresh) if (until <= now) this.fresh.delete(k);
        this.host.requestUpdate();
        this.schedule();
      },
      Math.max(0, next - Date.now()) + 20,
    );
  }
}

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

/** A JSON value whose formatted text takes more than one line: an object or an array that holds something. */
const opens = (v: unknown): v is object => !!v && typeof v === 'object' && Object.keys(v).length > 0;

const COPY_ICON = html`<svg class="ic" viewBox="0 0 16 16" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linejoin="round">
  <rect x="5.5" y="5.5" width="8" height="8" rx="1.5" /><path d="M10.5 3.5V3A1.5 1.5 0 0 0 9 1.5H4A1.5 1.5 0 0 0 2.5 3v5A1.5 1.5 0 0 0 4 9.5h.5" /></svg>`;

/** The button that copies an open JSON value's formatted text; for a moment after a click, whether the browser copied it. */
function copyButton(s: Shown, key: string, text: string) {
  const name = msg('Copy JSON', { desc: 'An icon button beside a JSON value shown whole: copies it' });
  const said = s.st.copied?.key === key ? s.st.copied : null;
  return html`<button type="button" class=${said ? 'jcopy said' : 'jcopy'} aria-label=${name} title=${name} @click=${() => void s.st.copy(key, text)}>${
    said
      ? html`<span data-done=${said.done ? 'true' : 'false'}><span class="mk" aria-hidden="true">${said.done ? '✓' : '✕'}</span> ${said.done ? msg('Copied') : msg('Not copied')}</span>`
      : COPY_ICON
  }</button>`;
}

/**
 * A JSON value on one line, cut at two lines (three in a row's field). An object or an array is a
 * button that opens its formatted text under it (`jsonBlock`), and closes it again; `key` names it
 * among the values of the task's lives.
 */
function jsonValue(s: Shown, key: string, v: unknown, cls = '') {
  const line = JSON.stringify(v) ?? String(v);
  if (!opens(v)) return html`<span class="ev jmono ${cls}">${line}</span>`;
  return html`<button type="button" class="jtoggle" aria-expanded=${s.st.isOpen(key) ? 'true' : 'false'} @click=${() => s.st.toggle(key)}>
    <span class="ev jmono ${cls}">${line}</span></button>`;
}

/** The formatted text of the JSON value `key` while it is open: on a well, selectable, with a button that copies it; a field's `name` before it. */
function jsonBlock(s: Shown, key: string, v: unknown, name = '') {
  if (!opens(v) || !s.st.isOpen(key)) return nothing;
  const text = JSON.stringify(v, null, 2);
  return html`<div class=${name ? 'jblock named' : 'jblock'}>${name ? html`<span class="jname jmono" title=${name}>${name}</span>` : nothing}<div class="jwell">
    <pre class="jmono">${text}</pre>${copyButton(s, key, text)}</div></div>`;
}

/** A value of a row's field: a string as it is, any other JSON as `jsonValue`. */
function cell(s: Shown, key: string, v: unknown) {
  if (v === undefined) return html`<span class="jdim">—</span>`;
  if (typeof v === 'string') return html`<span class="ev">${v}</span>`;
  return jsonValue(s, key, v);
}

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
  /** The life shown, by its number. */
  life: number;
  lives: ReadonlyMap<number, Life>;
  /** A life's name: `First run`, `Resumed run`, numbered when the task has several resumed lives. */
  heading: (life: number) => string;
  /** The life goes on: the task runs, waits or is queued in it in a live run. */
  open: boolean;
  /** The table's columns: the rows' fields (null: one column of their values), and whether it shows the numbers and the attempts. */
  fields: string[] | null;
  numbered: boolean;
  attempts: boolean;
  st: LifeState;
}

/** A row's time: when a session emitted it, with the date and the session in its tooltip; of a carried row, a mark before it, whose tooltip names the life that emitted it. */
function timeCell(s: Shown, r: EmittedRow) {
  const { row, life } = originOf(r, s.lives);
  const mark = life != null ? html`<span class="carried" title=${carriedTip(s.heading(life))}>${carriedText()}</span>` : nothing;
  return html`<td class="at" title=${facts(localTime(row.at, true), row.session)}>${mark}${localTime(row.at)}</td>`;
}

/**
 * A row: its number, a cell per field (or its value), its attempt and its time; under it, while the
 * reader has any of its JSON values open, a line as wide as the row with their formatted text.
 */
function rowLine(s: Shown, r: EmittedRow, fresh: boolean) {
  const key = `${s.life}:r${r.seq}`;
  const values: [string, string, unknown][] = s.fields
    ? s.fields.map((f) => [`${key}:${f}`, f, (r.row as Record<string, unknown>)[f]])
    : [[key, '', r.row]];
  const open = values.map(([k, f, v]) => jsonBlock(s, k, v, f)).filter((b) => b !== nothing);
  return html`<tr data-item="row" ?data-fresh=${fresh}>
    ${s.numbered ? html`<td class="n">${r.seq + 1}</td>` : nothing}
    ${s.fields ? values.map(([k, f, v]) => html`<td data-label=${f}>${cell(s, k, v)}</td>`) : html`<td>${cell(s, key, r.row)}</td>`}
    ${s.attempts ? html`<td class="n" data-label=${emittedAttemptHeader()}>${r.attempt + 1}</td>` : nothing}
    ${timeCell(s, r)}
  </tr>${
    open.length
      ? html`<tr class="jrow">${s.numbered ? html`<td class="n"></td>` : nothing}<td colspan=${values.length + (s.attempts ? 2 : 1)}>${open}</td></tr>`
      : nothing
  }`;
}

/** A question's or a notice's row: its block as wide as the fields, its attempt, if any, and when it was sent. */
function itemLine(
  s: Shown,
  item: 'ask' | 'notice',
  state: string,
  block: TemplateResult,
  attempt: number | null,
  at: string,
  tip: string,
  fresh: boolean,
) {
  return html`<tr data-item=${item} data-state=${state} ?data-fresh=${fresh}>
    ${s.numbered ? html`<td class="n"></td>` : nothing}
    <td class="item" colspan=${Math.max(1, s.fields?.length ?? 1)}>${block}</td>
    ${s.attempts ? (attempt === null ? html`<td class="n"></td>` : html`<td class="n" data-label=${emittedAttemptHeader()}>${attempt + 1}</td>`) : nothing}
    <td class="at" title=${tip || nothing}>${localTime(at)}</td>
  </tr>`;
}

/** The answer: its JSON, why the run sent it with no value, that the question waits for one while its life goes on, or none (`—`). */
function answerValue(s: Shown, q: TaskAsk) {
  const a = q.answer;
  if (!a) return s.open ? marked('asked', '◌', outcomeLabel('asked')) : html`<span class="jdim">—</span>`;
  if (a.no_value) return html`<span class="jdim" title=${a.no_value}>${noValueText(a.no_value)}</span>`;
  return jsonValue(s, `${s.life}:a${q.number}`, a.value, a.refused ? 'refused' : '');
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

/** A question's state: answered, waiting for its answer while its life goes on (`asked`, marked), or never answered. */
const stateOfAsk = (s: Shown, q: TaskAsk): 'answered' | 'asked' | 'unanswered' => (q.answer ? 'answered' : s.open ? 'asked' : 'unanswered');

function askLine(s: Shown, q: TaskAsk, fresh: boolean) {
  const [question, answer] = [`${s.life}:q${q.number}`, `${s.life}:a${q.number}`];
  const value = q.answer && !q.answer.no_value ? q.answer.value : undefined;
  const block = html`<div class="l1"><span class="lbl">${questionNumber(q.number + 1)}</span> ${jsonValue(s, question, q.question)}</div>
    ${jsonBlock(s, question, q.question)}
    <div class="l2"><span><span class="lbl">${answerLabel()}</span> ${answerValue(s, q)}</span> ${answerHanding(q.answer, s.open)}</div>
    ${jsonBlock(s, answer, value)}`;
  return itemLine(s, 'ask', stateOfAsk(s, q), block, q.attempt, q.at, facts(localTime(q.at, true), q.session), fresh);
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

function noticeLine(s: Shown, n: TaskNotice, fresh: boolean) {
  const id = typeof n.id === 'string' ? html`<span class="nid" title=${noticeIdTip()}>${noticeIdText(n.id)}</span>` : nothing;
  const block = html`<div class="l1"><span class="lbl">${noticeLabel()}</span> <span class="ntext" title=${n.text}>${n.text}${n.refused === 'long' ? '…' : ''}</span></div>
    <div class="l2"><span class="nfrom" title=${senderTip(n.sender)}>${senderText(n.sender)}</span> ${id} ${noticeOutcome(s, n)}</div>`;
  return itemLine(s, 'notice', stateOfNotice(n), block, null, n.at, localTime(n.at, true), fresh);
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

/** One item's row of the table. */
const itemRow = (s: Shown, item: LifeItem) => {
  const fresh = s.st.isFresh(s.life, item);
  return 'row' in item ? rowLine(s, item.row, fresh) : 'ask' in item ? askLine(s, item.ask, fresh) : noticeLine(s, item.notice, fresh);
};

/**
 * The life view: a line with the choice of the life when the task has several, the counts of the life
 * shown, and that the run stopped before the task ended in it, if it did (not while it is the current
 * life of a task that goes on); then its items, the oldest first. `shown` is the life the reader chose,
 * the latest when null or not among them; `choose` is called with the life the reader chooses; `st`
 * holds what arrived a moment ago, the values open and the value copied.
 */
export function lifePane(
  c: TaskContext,
  all: readonly Life[],
  shown: number | null,
  choose: (life: number) => void,
  st: LifeState,
): TemplateResult {
  const last = all[all.length - 1];
  const life = shownLife(all, shown);
  if (!last || !life) return html`<div class="meta">${noEmittedRows()}</div>`;
  const numbered = all.filter((l) => l.life > 0).length > 1;
  const heading = (n: number) => lifeHeading(n, numbered);
  const open = goesOn(c) && life === last;
  const cut = !!life.emitted && !life.emitted.ended && !open;
  const rows = life.emitted?.rows ?? [];
  const s: Shown = {
    life: life.life,
    lives: new Map(all.map((l) => [l.life, l])),
    heading,
    open,
    fields: rows.length ? fieldsOf(rows) : [],
    numbered: rows.length > 0,
    attempts: new Set([...rows.map((r) => r.attempt), ...life.asks.map((q) => q.attempt)]).size > 1,
    st,
  };
  const cols = s.fields ?? [emittedValueHeader()];
  const choice =
    all.length > 1
      ? html`<cae-segmented label=${lifeChoiceLabel()} .value=${String(life.life)}
          .options=${all.map((l) => ({ value: String(l.life), label: heading(l.life) }))}
          @cae-change=${(e: CustomEvent<{ value: string }>) => choose(Number(e.detail.value))}></cae-segmented>`
      : nothing;
  const line = [...counts(life), cut ? cutLifeText() : ''].filter(Boolean);
  const copied = st.copied ? (st.copied.done ? msg('Copied') : msg('Not copied')) : '';
  return html`<div class="lifeview">
    <div class="life">${choice}${line.map((f, i) => html`<span class=${i === line.length - 1 && cut ? 'meta cut' : 'meta'}>${f}</span>`)}</div>
    <span class="sr" role="status">${copied}</span>
    ${
      life.items.length
        ? html`<table class=${(s.fields?.length ?? 0) > 3 ? 'erows many' : 'erows'}>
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
              ${repeat(
                life.items,
                (item) => item.key,
                (item) => itemRow(s, item),
              )}
            </tbody>
          </table>`
        : html`<div class="meta">${noEmittedRows()}</div>`
    }
  </div>`;
}
