import { deriveRun, isPython, runRelative, type JournalRow, type Plan, type Procs } from '@contraagent/api';
import { localized, msg, str } from '@lit/localize';
import { LitElement, css, html, nothing, type PropertyValues, type TemplateResult } from 'lit';
import { customElement, property, state } from 'lit/decorators.js';
import { repeat } from 'lit/directives/repeat.js';
import { pageHidden, starts } from '@contraagent/elements';
import { axisTicks } from '@contraagent/elements/lanes';
import { statusWord } from '@contraagent/elements/primitives';
import { base } from '@contraagent/elements/styles';
import '@contraagent/elements/count/define';
import { concurrency } from '../../adapters/concurrency.js';
import { waterfall, type WaterfallBar, type WaterfallKind, type WaterfallTask } from '../../adapters/waterfall.js';
import { emit } from '../../core/events.js';
import { RememberedSet } from '../../core/memory.js';
import { getLocale } from '../../core/i18n.js';
import { outcomeTone } from '../../lib/tone.js';
import { clockFormat } from '../../words/clock-format.js';
import { facts, fmtDur, kindUnit, sentence, usd } from '../../words/format.js';
import { modelSwitch, notStartedCause, outcomeLabel, stopLabel, taskStatusLabel, waitCause } from '../../words/index.js';
import { deferredText } from '../../words/rests.js';
import './ca-concurrency.js';

/** A problem of the overview's list: its number there (0: none shown), and its tone. Its row says no more than its status: the list says why. */
export interface ProblemMark {
  n: number;
  tone: 'failed' | 'attention';
}

/** Where a note sits beside its bars: after the last, before the first, or on a line of its own (no bar). */
type NoteAt = 'after' | 'before' | 'line';

/** What runs a running task now, beside its bar: the model, and the worker in a run where one runs an agent session. */
interface LiveNote {
  model: string;
  worker: string;
}

/** A launch of the processes as its note; no worker for one on the run's own host. */
function launchNote(l: { model: string; worker?: string } | undefined): LiveNote | null {
  return l ? { model: l.model, worker: l.worker || '' } : null;
}

/** The most tasks a kind shows under it by default: a kind of more folds those with nothing to report into its row. */
const FOLD_OVER = 12;

/** The room an axis' label takes, px: a time since the start, and the line at now's. */
const LABEL_PX = 90;
const NOW_PX = 80;

/** The width of the track of a waterfall `width` px wide, as its styles set the columns (a rem of 16px). */
const trackPx = (width: number): number => (width > 760 ? width - 240 - 144 : width > 600 ? width - 160 - 144 : width - 136 - 10);

/**
 * Every task of the run in the pipeline's order under its kind, each try a bar
 * on one time axis (`waterfall`), its time and cost on the right. Beside a
 * task's bars, one phrase for what happened: its failure and the reason, the
 * failed attempts before it was done, a model switch, its corrections, why it
 * waits. Every task is a row under its kind; in a kind of more than 12 tasks,
 * those with nothing to report fold into the kind's row, which draws their bars.
 * A click on a kind folds or unfolds it, and the run's page remembers it. While the run lives,
 * a line marks now, the running bars grow, each with the model it runs on and
 * how long it has run, and a waiting task whose earlier tasks are done is a
 * dashed bar from then. A task's name opens it; the task open beside the
 * timeline (`taskKey`) has its row marked. Under the tasks, on the same axis,
 * the tasks running at once against their limits and those that waited
 * (`ca-concurrency`); the moment read there is a line through every row.
 *
 * @fires ca-open-task - `{key, view?}`: a task's name was clicked (a Python task: its output)
 * @slot corner - the head of the names' column, above the kinds (by default, its heading)
 */
@customElement('ca-waterfall')
@localized()
export class CaWaterfall extends LitElement {
  static override styles = [
    base,
    css`
      /* A row is a grid of the task's name, its track and two figures; the tracks of every row share one axis,
         so the notes, the line at now and the line at the moment read are placed by the same sum: the name's
         width, then a share of the track. */
      :host { display: block; container-type: inline-size; --nm: 15rem; --v: 4.5rem; --vs: calc(var(--v) * 2); --pad: var(--view-x, 12px); }
      @container (max-width: 760px) { .wf { --nm: 10rem; } }
      @container (max-width: 600px) {
        .wf { --nm: 8.5rem; --vs: 10px; }
        .v { display: none; }
        /* the switch above the axis, the axis on a line of its own */
        .hd { grid-template-rows: auto 22px; }
        .hd > .nm { grid-column: 1 / -1; padding-block: 4px 2px; }
        .hd > .ax { grid-column: 2; }
        /* a task's status word under its name when both do not fit */
        .t .nm { flex-wrap: wrap; row-gap: 0; }
        .t .nm .jstop { margin-inline-start: 0; min-width: 0; max-width: 100%; overflow: hidden; text-overflow: ellipsis; }
      }
      /* one strip of the overview's ledger, its sides open: the tasks and, under them, the tasks running at once */
      .wf { position: relative; font-size: var(--font-size-xs); background: var(--panel); overflow: clip; }
      /* --rh: a row's height (a kind's is taller); a faint line between two tasks, a firmer one where a kind begins */
      .row { --rh: 24px; position: relative; display: grid; grid-template-columns: var(--nm) minmax(0, 1fr) var(--vs); align-items: center; min-height: var(--rh);
        border-bottom: 1px solid var(--line-faint); }
      .row:has(+ .k) { border-bottom-color: var(--line); }
      .row.t:not(.cur, .hit):hover { background: color-mix(in srgb, var(--raise) 55%, transparent); }
      .vals { display: grid; grid-template-columns: 1fr 1fr; }
      /* the figures, and the axis' times, in the face of figures, their digits as wide as each other */
      .v { text-align: end; padding-inline-end: var(--pad); color: var(--text-2); font-family: var(--mono); font-variant-numeric: tabular-nums; white-space: nowrap; }
      .v.zero { color: var(--text-muted); }
      .hd { min-height: 32px; color: var(--text-muted); border-bottom-color: var(--line); }
      .hd .v { font-size: calc(var(--font-size-xs) * 11 / 12); letter-spacing: 0.03em; color: var(--text-muted); }
      .ax { position: relative; height: 100%; font-family: var(--mono); font-size: calc(var(--font-size-xs) * 11 / 12); letter-spacing: 0.03em; }
      .ax span { position: absolute; bottom: 7px; transform: translateX(-50%); white-space: nowrap; font-variant-numeric: tabular-nums; }
      .ax span.first { transform: none; left: 0; }
      /* the line at now, its time in a tag of the running status at its top */
      .ax span.now { left: 100%; transform: translateX(-100%); bottom: 6px; padding: 0 6px; line-height: 16px; border-radius: var(--radius-sm);
        border: 1px solid var(--status-running); background: var(--panel); color: var(--status-running); z-index: 3; }
      /* the axis' marks as lines down every track, the line at now and the line at the moment read (its time a tag at its top), over the rows */
      .grid, .nowl { position: absolute; top: 32px; bottom: 0; pointer-events: none; }
      .grid { left: var(--nm); right: var(--vs); }
      .grid i { position: absolute; top: 0; bottom: 0; border-left: 1px solid color-mix(in srgb, var(--line) 35%, transparent); }
      .nowl { left: calc(var(--nm) + (100% - var(--nm) - var(--vs)) * var(--x)); border-left: 1px solid var(--status-running); z-index: 2; }
      .guide { position: absolute; top: 0; bottom: 0; width: 0; left: calc(var(--nm) + (100% - var(--nm) - var(--vs)) * var(--g)); border-left: 1px solid var(--text-2);
        pointer-events: none; z-index: 3; }
      .guide b { position: absolute; top: 6px; transform: translateX(var(--gx, -50%)); padding: 0 6px; line-height: 16px; border-radius: var(--radius-sm);
        border: 1px solid var(--line2); background: var(--raise); color: var(--text); font-family: var(--mono); font-weight: 500; white-space: nowrap;
        font-variant-numeric: tabular-nums; }
      .nm { display: flex; align-items: center; gap: 6px; min-width: 0; padding-inline: var(--pad) 8px; white-space: nowrap; overflow: hidden; }
      .nm > :is(.no, .jstop) { flex: none; }
      .nm .jstop { margin-inline-start: auto; font-size: var(--font-size-xs); }
      .t .nm { padding-inline-start: calc(var(--pad) + 22px); }
      .k { --rh: 27px; background: var(--panel2); }
      .k .nm { font-family: var(--mono); font-weight: 600; color: var(--text); }
      .k .n { font-weight: 400; color: var(--text-muted); font-variant-numeric: tabular-nums; }
      button.fold, button.task { background: none; border: 0; padding: 0; cursor: pointer; text-align: start; min-width: 0; overflow: hidden; text-overflow: ellipsis; }
      button.fold { display: inline-flex; align-items: center; gap: 6px; font: inherit; color: inherit; }
      button.fold .chev { display: inline-block; width: 10px; color: var(--text-muted); transition: transform 0.15s; }
      button.fold[aria-expanded='true'] .chev { transform: rotate(90deg); }
      button.task { font-family: var(--mono); color: var(--text-2); }
      :is(button.fold, button.task):hover { color: var(--accent); }
      .k > .nm > .lone { display: inline-flex; align-items: center; gap: 6px; padding-inline-start: 16px; min-width: 0; overflow: hidden; text-overflow: ellipsis; }
      .no { display: inline-grid; place-items: center; min-width: 1.4em; height: 1.4em; padding: 0 3px; border-radius: var(--radius-sm); border: 1px solid var(--tone);
        color: var(--tone); font-family: var(--mono); font-size: 10px; font-weight: 600; font-variant-numeric: tabular-nums; line-height: 1; flex: none; }
      /* the row the reader came to from its problem: a tint that fades */
      .row.hit { animation: hit 1.8s var(--ease) both; }
      @keyframes hit { from { background: var(--accent-bg); } to { background: transparent; } }
      /* the task open beside the overview */
      .row.cur { background: var(--accent-bg); box-shadow: inset 2px 0 0 var(--accent); }
      .row.cur button.task { color: var(--text); }
      .tr { position: relative; height: var(--rh); }
      /* A finished try. An agent task's: a tint of the agents' colour with a line around it, its start a cap in that colour.
         A Python task's: a caliper, a line between two ends, a tick for a try of no length. The two read apart by their shape;
         colour fills a bar only for a status: failed, partly done, running. */
      .bar { position: absolute; top: calc((var(--rh) - 12px) / 2); height: 12px; min-width: 3px; box-sizing: border-box; }
      .bar:not(.sw), .bar.sw > .last { border-radius: var(--radius-sm); background: color-mix(in oklab, var(--agent) 18%, var(--panel2)); border: 1px solid var(--line2);
        border-inline-start: 2.5px solid var(--agent); }
      .bar.py { top: calc((var(--rh) - 8px) / 2); height: 8px; min-width: 2px; }
      .bar.py:not(.sw), .bar.py.sw > .last { border-radius: 0; border: 0; border-inline: 1.5px solid var(--text-2);
        background: linear-gradient(var(--text-2), var(--text-2)) center / 100% 1.5px no-repeat; }
      .bar[data-tone='failed'] { --st: var(--status-failed); }
      .bar[data-tone='partial'] { --st: var(--status-attention); }
      .bar[data-tone='running'] { --st: var(--status-running); }
      .bar[data-tone]:not(.sw), .bar.sw[data-tone] > .last { background: var(--st); border-color: var(--st); }
      /* a model switch: the hops before the last a failed outline, then a gap, then the last hop in its look */
      .bar.sw { display: flex; gap: 2px; }
      .bar.sw > i { min-width: 1px; box-sizing: border-box; }
      .bar.sw > .hop { flex: none; border-radius: var(--radius-sm); background: var(--status-failed-bg); border: 1px dashed var(--status-failed); }
      .bar.sw > .last { flex: 1 1 0; }
      .bar.wait { background: none; border: 1px dashed var(--text-muted); }
      /* a kind's row: its span from its first start to its last end a quiet bar capped at each end, each task folded into it the
         same bar on the same line, so the span is darker where more of them ran */
      .k .tr > .bar { top: calc((var(--rh) - 6px) / 2); height: 6px; border: 0; border-inline: 1.5px solid var(--text-muted);
        background: color-mix(in srgb, var(--text-muted) 16%, transparent); border-radius: 0; }
      .note { position: absolute; top: 0; line-height: var(--rh); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; color: var(--text-2); z-index: 1; }
      .note[data-tone='failed'] { color: var(--status-failed); }
      .note[data-tone='attention'] { color: var(--status-attention); }
      .note.after { left: calc(var(--nm) + (100% - var(--nm) - var(--vs)) * var(--x) + 8px); max-width: calc((100% - var(--nm) - var(--vs)) * (1 - var(--x)) - 10px); }
      .note.before { right: calc(var(--vs) + (100% - var(--nm) - var(--vs)) * (1 - var(--x)) + 8px); max-width: calc((100% - var(--nm) - var(--vs)) * var(--x) - 10px);
        text-align: end; }
      .note.line { position: static; grid-column: 2; max-width: none; line-height: 16px; padding-bottom: 3px; }
      /* a running task: the model it runs on, the worker, how long it has run */
      .note.live { color: var(--text-2); }
      .note.live .f + .f { margin-inline-start: 0.8em; }
      .note.live .model { font-family: var(--mono); }
      .note.live .el { font-family: var(--mono); font-variant-numeric: tabular-nums; color: var(--text); }
      /* narrow: a note takes its own line under its row's bars */
      @container (max-width: 600px) {
        .note:is(.after, .before) { position: static; grid-column: 1 / -1; max-width: none; padding-inline-start: calc(var(--pad) + 22px); text-align: start; line-height: 16px;
          padding-bottom: 3px; }
      }
      /* Forced colours: an agent task's bar a line around it and its cap a wider line; a Python task's caliper its ends and the
         line between them, which the gradient draws in the system's text colour; a bar of a status filled. */
      @media (forced-colors: active) {
        .bar:not(.sw), .bar.sw > .last { background: Canvas; border-color: CanvasText; }
        .bar.py:not(.sw), .bar.py.sw > .last { forced-color-adjust: none; background: linear-gradient(CanvasText, CanvasText) center / 100% 1.5px no-repeat, Canvas;
          border-color: CanvasText; }
        .bar.sw > .hop { background: Canvas; border-color: CanvasText; }
        .bar[data-tone]:not(.sw), .bar.sw[data-tone] > .last { background: Highlight; border-color: Highlight; }
        .bar.wait { background: none; border-color: CanvasText; }
        .k .tr > .bar { background: none; border-color: CanvasText; }
        .nowl { border-color: Highlight; }
        .ax span.now, .guide b { border-color: CanvasText; }
        .guide { border-color: CanvasText; }
        .row.hit { outline: 2px solid Highlight; outline-offset: -2px; }
        .row.cur { outline: 2px solid Highlight; outline-offset: -2px; box-shadow: none; }
      }
    `,
  ];

  @property({ attribute: false }) journal: JournalRow[] = [];
  @property({ attribute: false }) plan: Plan = { nodes: [], groups: [] };
  @property({ attribute: false }) procs: Procs | null = null;
  /** The run lives: a line marks now, and the running bars grow every second. */
  @property({ type: Boolean }) live = false;
  /** The run, for paths in reasons relative to it. */
  @property() run = '';
  /** The number of each task in the overview's list of problems, by key. */
  @property({ attribute: false }) marks: ReadonlyMap<string, ProblemMark> = new Map();
  /** The task open beside the timeline, by key: its row is marked, and shown though its kind is folded; null for none. */
  @property({ attribute: false }) taskKey: string | null = null;

  /** The kinds the reader folded or unfolded against their default (`FOLD_OVER`), in the memory of the run's page; made for `run`. */
  private flips: { run: string; set: RememberedSet } | null = null;
  /** The task the reader came to from its problem (`reveal`). */
  @state() private hit = '';
  /** The moment read on the tasks running at once (`ca-moment`), epoch ms; null for none. */
  @state() private moment: number | null = null;

  /** The element's width, px, for as many labels on the axis as fit. */
  @state() private width = 0;

  private timer: ReturnType<typeof setInterval> | null = null;
  private readonly resized =
    typeof ResizeObserver === 'undefined' ? null : new ResizeObserver(([e]) => (this.width = e?.contentRect.width ?? 0));

  override connectedCallback(): void {
    super.connectedCallback();
    this.resized?.observe(this);
  }

  override disconnectedCallback(): void {
    super.disconnectedCallback();
    this.resized?.disconnect();
    this.tick(false);
  }

  protected override updated(changed: PropertyValues<this>): void {
    if (changed.has('live')) this.tick(this.live);
  }

  private tick(on: boolean): void {
    if (on && !this.timer) this.timer = setInterval(() => !pageHidden() && this.requestUpdate(), 1000);
    if (!on && this.timer) {
      clearInterval(this.timer);
      this.timer = null;
    }
  }

  /** Shows a task's row: its kind unfolded, the row scrolled into view, tinted a moment, and its name focused. */
  async reveal(key: string): Promise<void> {
    const t = deriveRun(this.journal, this.plan).outcomes.get(key);
    if (!t) return;
    const count = deriveRun(this.journal, this.plan).rows.filter((r) => r.kind === t.kind).length;
    if (!this.isOpen(t.kind, count)) this.toggle(t.kind);
    // The tint starts again for a row the reader comes to again.
    this.hit = '';
    await this.updateComplete;
    this.hit = key;
    await this.updateComplete;
    const row = [...this.renderRoot.querySelectorAll<HTMLElement>('.row.t')].find((r) => r.dataset['key'] === key);
    row?.scrollIntoView({ block: 'center', behavior: 'smooth' });
    row?.querySelector<HTMLElement>('button.task')?.focus({ preventScroll: true });
  }

  private open(key: string, python: boolean): void {
    emit(this, 'ca-open-task', { key, ...(python ? { view: 'output' as const } : {}) });
  }

  /** The kinds the reader folded or unfolded, for this run. */
  private get flipped(): RememberedSet {
    if (this.flips?.run !== this.run) this.flips = { run: this.run, set: new RememberedSet(`timeline:${this.run}:flipped`, this) };
    return this.flips.set;
  }

  /** A kind shows every task under it: by default when it has `FOLD_OVER` tasks or fewer, else as the reader turned it. */
  private isOpen(kind: string, count: number): boolean {
    return count <= FOLD_OVER !== this.flipped.has(kind);
  }

  private toggle(kind: string): void {
    this.flipped.set(kind, !this.flipped.has(kind));
    this.requestUpdate();
  }

  override render() {
    const now = Date.now();
    const d = deriveRun(this.journal, this.plan);
    const wf = waterfall(d.rows, this.plan, this.procs, this.live, now, (key, age) => starts.at(`c:${key}`, age, now));
    if (!wf) return html`<div class="meta">${msg('No tasks')}</div>`;
    const span = wf.end - wf.start;
    const x = (t: number) => Math.min(1, Math.max(0, (t - wf.start) / span));
    const track = trackPx(this.width || 1400);
    // The marks at round times from the run's start, labelled by how long after it; the time of day is their tooltip.
    const { step } = axisTicks(wf, Math.max(1, Math.floor(track / LABEL_PX)));
    const ticks: { t: number; at: number }[] = [];
    for (let d = step; wf.start + d <= wf.end; d += step) ticks.push({ t: wf.start + d, at: d / span });
    const clock = clockFormat(getLocale(), false);
    const at = (t: number) => clock.format(new Date(t));
    const time = (t: number) => sinceStart(t - wf.start, step);
    // The first label stands at the start; a mark's label too close to it, to the end or to now's gives way.
    const labels = ticks.filter((t) => t.at * track > LABEL_PX * 1.2 && (1 - t.at) * track > (this.live ? NOW_PX : LABEL_PX / 2));
    // What runs now, by task key: the model and the worker beside its bar.
    const launches = new Map((this.procs?.launches ?? []).map((l) => [l.key, l]));
    return html`<div class="wf" style="--x:${x(now).toFixed(4)}">
      <div class="row hd">
        <span class="nm"><slot name="corner">${msg('Task')}</slot></span>
        <div class="ax" aria-hidden="true">
          <span class="first" title=${at(wf.start)}>${time(wf.start)}</span>
          ${labels.map((t) => html`<span style="left:${(t.at * 100).toFixed(2)}%" title=${at(t.t)}>${time(t.t)}</span>`)}
          ${this.live ? html`<span class="now" title=${at(now)}>${msg(str`Now ${time(now)}`)}</span>` : nothing}
        </div>
        <div class="vals"><span class="v">${msg('Time')}</span><span class="v">${msg('Cost')}</span></div>
      </div>
      <div class="grid" aria-hidden="true">${ticks.map((t) => html`<i style="left:${(t.at * 100).toFixed(2)}%"></i>`)}</div>
      ${repeat(
        wf.kinds,
        (k) => k.kind,
        (k) => this.kindRows(k, x, now, (key) => launchNote(launches.get(key))),
      )}
      <ca-concurrency .load=${concurrency(wf, this.plan, this.procs?.max_workers ?? null, this.live, now)} .start=${wf.start} .end=${wf.end}
        @ca-moment=${(e: CustomEvent<{ at: number | null }>) => (this.moment = e.detail.at)}></ca-concurrency>
      ${this.live ? html`<div class="nowl" aria-hidden="true"></div>` : nothing}
      ${this.moment === null ? nothing : this.guide(x(this.moment), this.moment - wf.start)}
    </div>`;
  }

  /** The line at the moment read, through every row, its time since the start at its top. */
  private guide(g: number, ms: number) {
    // Its time stays over the track at its ends.
    const gx = g < 0.06 ? '-1px' : g > 0.94 ? 'calc(-100% + 1px)' : '-50%';
    return html`<div class="guide" style="--g:${g.toFixed(4)};--gx:${gx}" aria-hidden="true"><b>${ms < 60e3 ? `${(Math.max(0, ms) / 1000).toFixed(1)}s` : fmtDur(ms / 1000)}</b></div>`;
  }

  /** A kind's row, then the rows of its tasks: those with something to report, the task open beside the timeline, or every one while the kind is unfolded. */
  private kindRows(k: WaterfallKind, x: (t: number) => number, now: number, live: (key: string) => LiveNote | null): TemplateResult {
    const quiet = k.tasks.filter((t) => t.quiet && t.task.key !== this.taskKey);
    const open = this.isOpen(k.kind, k.tasks.length);
    const folded = open ? [] : quiet;
    const rows = open ? k.tasks : k.tasks.filter((t) => !quiet.includes(t));
    // Who executes the kind's tasks is its tooltip's: no sign of its own to learn.
    const who = k.python ? msg('Python task') : msg('Agent task');
    const name = html`<span>${k.kind}</span><span class="n">${k.finished}/${k.tasks.length}</span>`;
    const id = `k-${k.kind}`;
    return html`<div class="row k" role="group" aria-label=${k.kind}>
        <div class="nm">${
          quiet.length
            ? html`<button type="button" class="fold" aria-expanded=${open ? 'true' : 'false'} aria-controls=${id}
                title=${`${who}\n${open ? msg('Hide tasks done with no retry, correction or model switch') : msg(str`Show ${quiet.length} tasks done with no retry, correction or model switch`)}`}
                @click=${() => this.toggle(k.kind)}><span class="chev" aria-hidden="true">›</span>${name}</button>`
            : html`<span class="lone" title=${who}>${name}</span>`
        }</div>
        <div class="tr" aria-hidden="true">${this.kindTrack(k, folded, x, now)}</div>
        <div class="vals">${this.figures(k.wall, k.cost, k.costUnknown, k.python)}</div>
      </div>
      <div id=${id} role="list" aria-label=${k.kind}>${repeat(
        rows,
        (t) => t.task.key,
        (t) => this.taskRow(t, x, now, live(t.task.key)),
      )}</div>`;
  }

  /** A kind's track: from its first start to its last end, and the bars of the tasks folded into it. */
  private kindTrack(k: WaterfallKind, folded: readonly WaterfallTask[], x: (t: number) => number, now: number) {
    const span = k.span ? html`<i class="bar span" style=${box(k.span, x, now)}></i>` : nothing;
    return html`${span}${folded.flatMap((t) => t.bars.map((b) => html`<i class="bar ${k.python ? 'py' : ''}" style=${box(b, x, now)}></i>`))}`;
  }

  private taskRow(t: WaterfallTask, x: (tm: number) => number, now: number, launch: LiveNote | null): TemplateResult {
    const { task } = t;
    const mark = this.marks.get(task.key);
    const python = isPython(task);
    const running = task.outcome === 'running' ? t.bars.find((b) => b.end === null) : undefined;
    // A problem the overview lists says why there: its row, only its status. A running task says what it runs on and for how long.
    const note = running ? null : mark ? null : this.note(t);
    const at = this.noteAt(t, x, now);
    const label = task.unit || task.kind;
    const pass = task.pass && task.pass > 1 ? msg(str`Pass ${task.pass}`) : '';
    const tone = outcomeTone(task.outcome);
    const current = task.key === this.taskKey;
    // A status in words where no bar's colour or note says it: not for a task done, done after retrying (its note says so) or running (its bar).
    const word =
      task.outcome === 'done' || task.outcome === 'skipped' || task.outcome === 'recovered'
        ? nothing
        : task.outcome === 'running'
          ? html`<span class="sr">${taskStatusLabel(task.outcome, this.live)}</span>`
          : statusWord({ text: taskStatusLabel(task.outcome, this.live), tone });
    return html`<div class="row t ${this.hit === task.key ? 'hit' : ''} ${current ? 'cur' : ''}" role="listitem" data-key=${task.key}>
      <div class="nm">
        ${mark?.n ? html`<span class="no" data-tone=${mark.tone}><span aria-hidden="true">${mark.n}</span><span class="sr">${msg(str`Problem ${mark.n}`)}</span></span>` : nothing}
        <button type="button" class="task" title=${facts(kindUnit(task), task.key)} aria-current=${current ? 'true' : nothing}
          @click=${() => this.open(task.key, python)}>${label}${pass ? ` ${pass}` : ''}</button>
        ${word}
      </div>
      <div class="tr" aria-hidden="true">
        ${t.bars.map((b) => this.bar(b, python, now, x))}
        ${t.readySince !== null ? html`<i class="bar wait" style=${box({ start: t.readySince, end: null }, x, now)}></i>` : nothing}
      </div>
      ${running ? this.liveNote(running, launch, at) : nothing}
      ${note ? html`<span class="note ${at.at}" data-tone=${note.tone || nothing} style="--x:${at.x.toFixed(4)}" title=${note.tip || note.text}>${note.text}</span>` : nothing}
      <div class="vals">${running ? nothing : this.figures(t.wall, t.cost, t.costUnknown, python, t.bars.length > 0)}</div>
    </div>`;
  }

  /**
   * Beside a running bar: the model its agent session runs on, the worker (in a run where one runs an
   * agent session), how long it has run. Before the bar where there is room, else on a line under it.
   */
  private liveNote(b: WaterfallBar, launch: LiveNote | null, at: { at: NoteAt; x: number }) {
    const room = at.at === 'after' ? 1 - at.x : at.x;
    const place = room * trackPx(this.width || 1400) >= 150 ? at.at : 'line';
    return html`<span class="note live ${place}" style="--x:${at.x.toFixed(4)}"><span class="sr">${msg('running')}</span>${
      launch?.model ? html`<span class="f model">${launch.model}</span>` : nothing
    }${launch?.worker ? html`<span class="f">${msg(str`Worker ${launch.worker}`)}</span>` : nothing}<span class="f el"><cae-elapsed .since=${b.start}></cae-elapsed></span></span>`;
  }

  private bar(b: WaterfallBar, python: boolean, now: number, x: (t: number) => number) {
    const tip = b.row
      ? facts(stopLabel(b.row.stop), fmtDur(b.row.wall_s), modelSwitch(b.row.hops, null, b.row.skipped_hops))
      : outcomeLabel('running');
    const tone = b.tone === 'done' ? nothing : b.tone;
    if (!b.before) return html`<i class="bar ${python ? 'py' : ''}" data-tone=${tone} style=${box(b, x, now)} title=${tip}></i>`;
    // A model switch: the hops before the last, a gap, then the last hop.
    return html`<i class="bar sw ${python ? 'py' : ''}" data-tone=${tone} style=${box(b, x, now)} title=${tip}><i class="hop" style="flex-basis:calc(${(b.before * 100).toFixed(1)}% - 1px)"></i><i class="last"></i></i>`;
  }

  /** A task's time and cost; a Python task has no cost, and a task with no try no time. */
  private figures(wall: number, cost: number, unknown: number, python: boolean, ran = true) {
    return html`<span class="v ${wall < 0.05 ? 'zero' : ''}">${ran ? fmtDur(wall) : ''}</span><span class="v">${
      python ? '' : unknown && !cost ? '—' : cost ? usd(cost) : ''
    }</span>`;
  }

  /** Where a task's note goes: after its last bar while there is room, else before its first; on its own line with no bar. */
  private noteAt(t: WaterfallTask, x: (tm: number) => number, now: number): { at: NoteAt; x: number } {
    const starts = [...t.bars.map((b) => b.start), ...(t.readySince !== null ? [t.readySince] : [])];
    if (!starts.length) return { at: 'line', x: 0 };
    const first = x(Math.min(...starts));
    const last = t.readySince !== null || t.bars.some((b) => b.end === null) ? 1 : x(Math.max(...t.bars.map((b) => b.end ?? now)));
    return 1 - last >= 0.3 || 1 - last >= first ? { at: 'after', x: last } : { at: 'before', x: first };
  }

  /** One phrase for what happened to a task, its tone, and its detail for a tooltip; null for a task with nothing to report. */
  private note(t: WaterfallTask): { text: string; tone: 'failed' | 'attention' | ''; tip?: string } | null {
    const { task } = t;
    const last = task.attempts[task.attempts.length - 1];
    const reason = (r: JournalRow | undefined) => runRelative(r?.reason || stopLabel(r?.stop), this.run);
    switch (task.outcome) {
      case 'failed':
        return { text: reason(last), tone: 'failed' };
      case 'partial':
        return { text: reason(last), tone: 'attention' };
      case 'not_started': {
        const cause = notStartedCause(task, deriveRun(this.journal, this.plan).outcomes, this.run);
        return { text: cause ? sentence(cause) : reason(last), tone: 'attention' };
      }
      case 'waiting':
        return this.waitNote(t);
      case 'cancelled':
        return task.cancelled ? { text: task.cancelled, tone: '' } : null;
      default: {
        const notes = doneNotes(t, this.run);
        return notes.length ? { text: notes.map((n) => n.text).join('\u2003'), tone: '', tip: notes.map((n) => n.tip).join('\n') } : null;
      }
    }
  }

  /** Why a task waits: the earlier tasks it waits for; once they are done, what holds it (the run's cost limit, its running at once); after the run, why it was not run. */
  private waitNote(t: WaterfallTask): { text: string; tone: '' } | null {
    const { task } = t;
    if (!this.live) {
      const why = deferredText(task.deferredCause, task.deferred, task.deferredIn, task.deferredBox);
      return why ? { text: why, tone: '' } : null;
    }
    if (task.waits_for.length) {
      const outcomes = deriveRun(this.journal, this.plan).outcomes;
      return { text: sentence(waitCause(task.waits_for.map((k) => outcomes.get(k) ?? { kind: k }))), tone: '' };
    }
    const spend = this.plan.run_spend;
    if (spend && spend.spent_usd >= spend.max_run_spend_usd) return { text: msg('Run cost limit reached'), tone: '' };
    const max = this.procs?.max_workers ?? 0;
    const busy = (this.procs?.launches.length ?? 0) + (this.procs?.python_tasks.length ?? 0);
    return max && busy >= max ? { text: msg(str`${busy} of ${max} running at once`), tone: '' } : null;
  }
}

/**
 * What a task took beyond one try, in short words, each with its detail for a tooltip: its failed
 * attempts (then done, once it was), its model switches, its corrections; none for a task done at once.
 */
export function doneNotes(t: WaterfallTask, run: string): { text: string; tip: string }[] {
  const out: { text: string; tip: string }[] = [];
  const n = t.failures.length;
  if (n) {
    const why = runRelative(t.failures[0]!.reason || stopLabel(t.failures[0]!.stop), run);
    out.push({
      text: t.task.outcome === 'recovered' ? msg(str`Failed ${n} → done`) : msg(str`Failed ${n}`),
      tip: n === 1 ? msg(str`1 failed attempt: ${why}`) : msg(str`${n} failed attempts: ${why}`),
    });
  }
  if (t.switches.length) {
    out.push({
      text: msg('Model switched'),
      tip: t.switches.map((r) => msg(str`Model switch ${modelSwitch(r.hops, null, r.skipped_hops)}`)).join('\n'),
    });
  }
  if (t.corrections) out.push({ text: msg(str`Corrections ${t.corrections}`), tip: msg(str`${t.corrections} corrections`) });
  return out;
}

/** How long after the run's start a mark of its axis is, `ms`, for marks `step` ms apart: `0s`, `4s`, `1.5s`, `2m`, `1h 30m`. */
export function sinceStart(ms: number, step: number): string {
  const s = Math.max(0, ms) / 1000;
  if (s < 0.05) return '0s';
  if (step < 1000) return `${s.toFixed(1)}s`;
  if (s < 59.5) return `${Math.round(s)}s`;
  if (step % 60e3 === 0 && s < 3600) return `${Math.round(s / 60)}m`;
  return fmtDur(s);
}

/** A bar's place on its track, in percent; a running bar ends at now. */
function box(b: { start: number; end: number | null }, x: (t: number) => number, now: number): string {
  const left = x(b.start) * 100;
  const width = Math.max(0, x(b.end ?? now) * 100 - left);
  // A bar shorter than its least width ends at the track's end at the latest.
  return `left:min(${left.toFixed(3)}%, 100% - max(3px, ${width.toFixed(3)}%));width:${width.toFixed(3)}%`;
}

declare global {
  interface HTMLElementTagNameMap {
    'ca-waterfall': CaWaterfall;
  }
}
