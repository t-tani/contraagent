import { localized, msg, str } from '@lit/localize';
import { LitElement, css, html, nothing, type PropertyValues } from 'lit';
import { customElement, property, state } from 'lit/decorators.js';
import { base } from '@contraagent/elements/styles';
import { stepAt, waitingCount, type Load, type LoadDeferral, type LoadLane, type LoadStep } from '../../adapters/concurrency.js';
import { emit } from '../../core/events.js';
import { getLocale } from '../../core/i18n.js';
import { clockFormat } from '../../words/clock-format.js';
import { facts } from '../../words/format.js';
import { deferredText } from '../../words/rests.js';

/** The heights of a lane's drawing, px: the run's and a kind's. */
const RUN_H = 22;
const KIND_H = 16;

/** Deferrals closer than this share of the axis are one mark. */
const NEAR = 0.006;

/** Deferrals at one mark, grouped by their cause in words. */
interface Mark {
  at: number;
  x: number;
  causes: [string, number][];
}

/**
 * Under the timeline (`ca-waterfall`), on its time axis: how many tasks ran at once
 * against the run's limit, and for each kind with a limit of its own, against that
 * one (a lane each); above the tasks that ran, the tasks that a limit held back; a
 * mark at each moment the queue left tasks not run. A pointer or
 * the arrow keys on a lane read its numbers at a moment, and the moment goes to
 * the timeline (`ca-moment`), which draws a line through every row at it.
 *
 * Its rows take the waterfall's columns: `--nm` (the names), `--vs` (the figures).
 *
 * @fires ca-moment - `{at}`, not bubbling: the moment read on a lane, epoch ms; null once none is
 */
@customElement('ca-concurrency')
@localized()
export class CaConcurrency extends LitElement {
  static override styles = [
    base,
    css`
      /* a part of its own under the tasks: a line and some room above it */
      :host { display: block; border-top: 1px solid var(--line); padding-top: 6px; }
      .lane { position: relative; display: grid; grid-template-columns: var(--nm, 15rem) minmax(0, 1fr) var(--vs, 9rem); align-items: stretch;
        border-bottom: 1px solid var(--line-faint); }
      .lane:last-child { border-bottom: 0; }
      .nm { display: flex; flex-wrap: wrap; align-items: center; gap: 0 6px; min-width: 0; padding-inline: var(--pad, 0) 8px; line-height: 1.25; overflow: hidden; color: var(--text-2); }
      .nm > * { white-space: nowrap; }
      .nm .k { font-family: var(--mono); color: var(--text); }
      .nm .n { color: var(--text-muted); font-variant-numeric: tabular-nums; }
      .v { display: flex; align-items: center; justify-content: flex-end; padding-inline-end: var(--pad, 8px); color: var(--text-muted); white-space: nowrap;
        font-family: var(--mono); font-variant-numeric: tabular-nums; overflow: hidden; }
      /* a phone: the label wraps under its name, the figures column is gone */
      @container (max-width: 600px) {
        .v { display: none; }
        .nm { padding-block: 2px; }
      }
      .tr { position: relative; height: 40px; outline-offset: -2px; touch-action: pan-y; cursor: crosshair; }
      .lane.kind .tr { height: 28px; }
      .tr:focus-visible { outline: 2px solid var(--accent); }
      svg { position: absolute; inset: 6px 0 4px 0; width: 100%; height: calc(100% - 10px); overflow: visible; }
      /* the tasks that ran at once: a quiet area under a line, neutral as the bars above it, whose sum it is */
      .run { fill: color-mix(in oklab, var(--text-muted) 18%, transparent); }
      .run-top { fill: none; stroke: var(--text-muted); stroke-width: 1.5; stroke-linejoin: round; }
      /* the tasks a limit held back, waiting: a band in the waiting tone over the tasks that ran, its top a dashed line */
      .held { fill: var(--status-muted-bg); }
      .held-top { fill: none; stroke: var(--status-muted); stroke-width: 1; stroke-dasharray: 3 2; }
      /* the limit: a solid line across the lane at its height, apart from the dashed top of the tasks held back */
      .cap { position: absolute; left: 0; right: 0; border-top: 1px solid color-mix(in oklab, var(--text-muted) 75%, transparent); pointer-events: none; }
      .dm { position: absolute; top: 0; bottom: 0; width: 0; border-left: 2px solid var(--status-attention); pointer-events: none; }
      .dm::before { content: ''; position: absolute; top: 0; left: -5px; border: 4px solid transparent; border-top: 5px solid var(--status-attention); }
      .tip { position: absolute; bottom: calc(100% + 4px); z-index: 4; padding: 4px 8px; border-radius: var(--radius-lg); border: 1px solid var(--line2);
        background: var(--raise); box-shadow: 0 2px 8px rgb(0 0 0 / 0.18); color: var(--text); white-space: nowrap; pointer-events: none;
        font-variant-numeric: tabular-nums; }
      @media (forced-colors: active) {
        .run { fill: CanvasText; }
        .run-top { stroke: CanvasText; }
        .held { fill: Canvas; }
        .held-top { stroke: CanvasText; }
        .cap { border-top-color: CanvasText; }
        .dm { border-left-color: Highlight; }
        .dm::before { border-top-color: Highlight; }
        .tip { border-color: CanvasText; }
      }
    `,
  ];

  @property({ attribute: false }) load: Load | null = null;
  /** The time axis, epoch ms: the waterfall's. */
  @property({ type: Number }) start = 0;
  @property({ type: Number }) end = 1;

  /** The moment read (epoch ms) and the lane it is read on; null when none is. */
  @state() private at: number | null = null;
  @state() private lane = 0;
  /** The width of a lane's track, px: its drawing is in px, so its lines keep their width. */
  @state() private w = 0;

  private readonly resized =
    typeof ResizeObserver === 'undefined'
      ? null
      : new ResizeObserver(() => (this.w = this.renderRoot.querySelector('.tr')?.clientWidth ?? 0));

  override connectedCallback(): void {
    super.connectedCallback();
    this.resized?.observe(this);
  }

  override disconnectedCallback(): void {
    super.disconnectedCallback();
    this.resized?.disconnect();
  }

  protected override updated(changed: PropertyValues): void {
    if (changed.has('at')) emit(this, 'ca-moment', { at: this.at }, { bubbles: false });
  }

  private x(t: number): number {
    return Math.min(1, Math.max(0, (t - this.start) / Math.max(1, this.end - this.start)));
  }

  override render() {
    const load = this.load;
    if (!load) return nothing;
    const marks = this.marks(load.deferrals);
    // One strip: a kind's own lane only where its limit held tasks back.
    const lanes = load.lanes.filter((l, i) => i === 0 || l.steps.some((s) => s.waiting.kind > 0));
    return html`${lanes.map((l, i) => this.laneRow(l, i, i === 0 ? marks : []))}`;
  }

  /** The deferrals as marks on the axis: those close to each other together. */
  private marks(deferrals: readonly LoadDeferral[]): Mark[] {
    const out: Mark[] = [];
    for (const d of deferrals) {
      const x = this.x(d.at);
      const cause = deferredText(d.cause, d.reason) || msg('Not run');
      let m = out[out.length - 1];
      if (!m || x - m.x > NEAR) out.push((m = { at: d.at, x, causes: [] }));
      const c = m.causes.find(([w]) => w === cause);
      if (c) c[1]++;
      else m.causes.push([cause, 1]);
    }
    return out;
  }

  private laneRow(l: LoadLane, i: number, marks: Mark[]) {
    const top = Math.max(l.limit ?? 0, l.peak, 1);
    const ymax = Math.max(top, Math.min(l.peakDemand, top * 2));
    const h = l.kind === null ? RUN_H : KIND_H;
    const w = this.w || 1000;
    const y = (v: number) => h - (Math.min(v, ymax) / ymax) * h;
    const name = l.kind === null ? msg('Running at once') : l.kind;
    const peak = l.limit ? msg(str`Peak ${l.peak} of ${l.limit}`) : msg(str`Peak ${l.peak}`);
    const reading = this.at !== null ? this.reading(l, this.at, marks) : null;
    const shown = reading && this.lane === i;
    const x = this.at !== null ? this.x(this.at) : 0;
    return html`<div class="lane ${l.kind === null ? 'run' : 'kind'}">
      <div class="nm" title=${msg('Limit: max_concurrent')}>${l.kind === null ? html`<span>${name}</span>` : html`<span class="k">${name}</span>`} <span class="n">${peak}</span></div>
      <div class="tr" tabindex="0" role="slider" aria-label=${facts(name, peak)} aria-valuemin=${this.start} aria-valuemax=${this.end}
        aria-valuenow=${this.at ?? this.start} aria-valuetext=${reading ? facts(...reading) : facts(name, peak)}
        @pointermove=${(e: PointerEvent) => this.point(e, i)} @pointerdown=${(e: PointerEvent) => this.point(e, i)}
        @pointerleave=${() => this.leave()} @focus=${() => this.focusLane(l, i)} @blur=${() => this.leave(true)} @keydown=${(e: KeyboardEvent) => this.key(e, l, i)}>
        <svg viewBox="0 0 ${w} ${h}" preserveAspectRatio="none" aria-hidden="true">
          <path class="run" d=${this.band(
            l.steps,
            () => 0,
            (s) => s.running,
            y,
            w,
          )}></path>
          <path class="run-top" vector-effect="non-scaling-stroke" d=${this.top(l.steps, y, w)}></path>
          <path class="held" d=${this.band(
            l.steps,
            (s) => s.running,
            (s) => s.running + waitingCount(s.waiting),
            y,
            w,
          )}></path>
          <path class="held-top" vector-effect="non-scaling-stroke" d=${this.heldTop(l.steps, y, w)}></path>
        </svg>
        ${l.limit ? html`<i class="cap" style="top:calc(5px + (100% - 8px) * ${(y(l.limit) / h).toFixed(4)})"></i>` : nothing}
        ${marks.map((m) => html`<i class="dm" style="left:${(m.x * 100).toFixed(2)}%"></i>`)}
        ${shown ? this.tip(reading, x) : nothing}
      </div>
      <div class="v"></div>
    </div>`;
  }

  /** The area between two counts of each step, as a path of the lane's `viewBox` (`w` wide); '' when it is empty everywhere. */
  private band(
    steps: readonly LoadStep[],
    lo: (s: LoadStep) => number,
    hi: (s: LoadStep) => number,
    y: (v: number) => number,
    w: number,
  ): string {
    if (!steps.some((s) => hi(s) > lo(s))) return '';
    const px = (t: number) => (this.x(t) * w).toFixed(2);
    const up = steps.map((s) => `L${px(s.start)},${y(hi(s)).toFixed(2)}L${px(s.end)},${y(hi(s)).toFixed(2)}`);
    const down = [...steps].reverse().map((s) => `L${px(s.end)},${y(lo(s)).toFixed(2)}L${px(s.start)},${y(lo(s)).toFixed(2)}`);
    return `M${px(steps[0]!.start)},${y(lo(steps[0]!)).toFixed(2)}${up.join('')}${down.join('')}Z`;
  }

  /**
   * The line along the top of the tasks running, as a path of the lane's `viewBox`: over each stretch of steps
   * with any running, up from the baseline and down to it at its ends; '' when none ran.
   */
  private top(steps: readonly LoadStep[], y: (v: number) => number, w: number): string {
    const px = (t: number) => (this.x(t) * w).toFixed(2);
    const base = y(0).toFixed(2);
    let d = '';
    let open = false;
    for (const s of steps) {
      if (!s.running) {
        if (open) d += `L${px(s.start)},${base}`;
        open = false;
        continue;
      }
      const top = y(s.running).toFixed(2);
      d += `${open ? 'L' : `M${px(s.start)},${base}L`}${px(s.start)},${top}L${px(s.end)},${top}`;
      open = true;
    }
    const last = steps[steps.length - 1];
    return open && last ? `${d}L${px(last.end)},${base}` : d;
  }

  /** The top of the tasks held back, only over the steps where a limit held any. */
  private heldTop(steps: readonly LoadStep[], y: (v: number) => number, w: number): string {
    const px = (t: number) => (this.x(t) * w).toFixed(2);
    return steps
      .filter((s) => waitingCount(s.waiting) > 0)
      .map((s) => {
        const top = y(s.running + waitingCount(s.waiting)).toFixed(2);
        return `M${px(s.start)},${top}L${px(s.end)},${top}`;
      })
      .join('');
  }

  /** What a lane says of a moment: its time, how many ran of its limit, how many waited for what, and the tasks not run then. */
  private reading(l: LoadLane, t: number, marks: Mark[]): string[] {
    const s = stepAt(l, t);
    const n = s?.running ?? 0;
    const w = s?.waiting ?? { slots: 0, kind: 0 };
    const near = marks.filter((m) => Math.abs(m.x - this.x(t)) <= NEAR);
    return [
      clockFormat(getLocale(), false).format(new Date(t)),
      l.limit ? msg(str`${n} of ${l.limit} running`) : msg(str`${n} running`),
      w.slots ? msg(str`${w.slots} waiting at the run's limit`) : '',
      w.kind ? msg(str`${w.kind} waiting at their kind's limit`) : '',
      ...near.flatMap((m) => m.causes.map(([cause, k]) => msg(str`${k} not run: ${cause}`))),
    ].filter(Boolean);
  }

  /** A moment's numbers beside the line at it; its time heads the line, over the timeline's axis. */
  private tip(reading: string[], x: number) {
    const [, ...rest] = reading;
    const at = (x * 100).toFixed(2);
    // Beside the line, on the side with room.
    const style = x > 0.6 ? `right:calc(${(100 - x * 100).toFixed(2)}% + 6px)` : `left:calc(${at}% + 6px)`;
    return html`<div class="tip" style=${style} aria-hidden="true">${rest.map((r) => html`<div>${r}</div>`)}</div>`;
  }

  private point(e: PointerEvent, lane: number): void {
    const r = (e.currentTarget as HTMLElement).getBoundingClientRect();
    if (!r.width) return;
    const f = Math.min(1, Math.max(0, (e.clientX - r.left) / r.width));
    this.at = this.start + f * (this.end - this.start);
    this.lane = lane;
  }

  private leave(blurred = false): void {
    const focused = this.renderRoot.querySelector('.tr:focus');
    if (blurred || !focused) this.at = null;
  }

  /** A lane takes the focus: its moment with the most tasks running and waiting, unless one is read. */
  private focusLane(l: LoadLane, i: number): void {
    this.lane = i;
    if (this.at !== null) return;
    const most = l.steps.reduce<LoadStep | null>(
      (a, s) => (!a || s.running + waitingCount(s.waiting) > a.running + waitingCount(a.waiting) ? s : a),
      null,
    );
    this.at = most ? (most.start + most.end) / 2 : this.start;
  }

  /** The arrow keys go to the step before or after, Home and End to the first and the last. */
  private key(e: KeyboardEvent, l: LoadLane, i: number): void {
    if (!l.steps.length) return;
    const now = this.at ?? this.start;
    const idx = l.steps.findIndex((s) => now >= s.start && now < s.end);
    let next: LoadStep | undefined;
    if (e.key === 'ArrowRight' || e.key === 'ArrowUp') next = l.steps[idx < 0 ? 0 : Math.min(l.steps.length - 1, idx + 1)];
    else if (e.key === 'ArrowLeft' || e.key === 'ArrowDown') next = l.steps[idx < 0 ? 0 : Math.max(0, idx - 1)];
    else if (e.key === 'Home') next = l.steps[0];
    else if (e.key === 'End') next = l.steps[l.steps.length - 1];
    else if (e.key === 'Escape') {
      this.at = null;
      return;
    } else return;
    e.preventDefault();
    if (next) {
      this.at = (next.start + next.end) / 2;
      this.lane = i;
    }
  }
}

declare global {
  interface HTMLElementTagNameMap {
    'ca-concurrency': CaConcurrency;
  }
}
