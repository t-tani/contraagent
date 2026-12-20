import { isBad, isPython, result, runRelative, type JournalRow, type Plan } from '@contraagent/api';
import { localized, msg, str } from '@lit/localize';
import { LitElement, css, html, nothing } from 'lit';
import { customElement, state } from 'lit/decorators.js';
import { repeat } from 'lit/directives/repeat.js';
import { base } from '@contraagent/elements/styles';
import { emit, type OpenTaskDetail } from '../../core/events.js';
import { kindUnit } from '../../words/format.js';
import { outcomeLabel, stopLabel } from '../../words/index.js';
import { endedWords } from '../../words/run-line.js';

/** The toast's status: its mark and the colour of its edge. */
export type ToastKind = 'done' | 'failed' | 'attention';

interface Toast {
  id: number;
  kind: ToastKind;
  title: string;
  sub: string;
  /** The task it is about, which a click opens; null for none. */
  task: OpenTaskDetail | null;
  out: boolean;
}

/** What `show` takes: the toast's status, its title, the line under it, and the task a click opens. */
export type ToastArgs = [kind: ToastKind, title: string, sub: string, task?: OpenTaskDetail | null];

/**
 * The toast for a journal row that just arrived, for a reader away from the overview: a failed
 * attempt only, by its task's name, the word the timeline gives it and its reason; null for any
 * other row, which the timeline shows as it comes.
 */
export function rowToast(row: JournalRow, run: string): ToastArgs | null {
  if (!isBad(row) || row.stop === 'invalid_input') return null;
  return [
    'failed',
    msg(str`${kindUnit(row)}: ${outcomeLabel('failed')}`),
    runRelative(row.reason || stopLabel(row.stop), run).slice(0, 110),
    isPython(row) ? { key: row.key, view: 'output' } : { key: row.key },
  ];
}

/** The toast for the end of the run the monitor shows: its name and how it went, as the overview's state says it. */
export function endToast(run: string, plan: Plan): ToastArgs {
  const r = result(plan);
  return [r.failed ? 'failed' : r.left || r.notStarted ? 'attention' : 'done', msg(str`${run}: ${endedWords(plan)}`), ''];
}

const ICON: Record<ToastKind, string> = { done: '✓', failed: '✕', attention: '◌' };
const SHOW_MS = 5200;
const MAX = 4;

/**
 * Short messages in a corner (toasts): what a reader away from the overview would miss, a
 * failed attempt and the end of the run; each leaves on its own after a few seconds, and stays
 * while the pointer is on it. A click on a failed attempt's opens its task. A screen reader
 * hears each one: a failure at once, the others when it is idle.
 *
 * @fires ca-open-task - `{key, view?}`: a toast about a task was clicked
 */
@customElement('ca-toasts')
@localized()
export class CaToasts extends LitElement {
  static override styles = [
    base,
    css`
      :host { position: fixed; right: 18px; bottom: 18px; display: flex; flex-direction: column; gap: 8px; z-index: 60; pointer-events: none; }
      .toast { position: relative; pointer-events: auto; min-width: 240px; max-width: 380px; padding: 10px 34px 10px 14px; border-radius: var(--radius-lg);
        background: var(--panel2); border: 1px solid var(--line2); box-shadow: 0 12px 32px color-mix(in srgb, var(--shadow) 50%, transparent);
        display: flex; gap: 10px; align-items: flex-start; animation: toast-in 0.35s var(--ease) both; }
      .toast.out { animation: toast-out 0.35s var(--ease) both; }
      .ti { font-size: var(--font-size-lg); line-height: 1.2; }
      b { display: block; font-size: var(--font-size-sm); }
      span.sub { font-size: var(--font-size-xs); color: var(--text-muted); }
      .ti { color: var(--text-muted); }
      .toast[data-tone] .ti { color: var(--tone); }
      .toast[data-tone='failed'], .toast[data-tone='attention'] { border-color: color-mix(in srgb, var(--tone) 50%, var(--line2)); }
      .toast.task { cursor: pointer; }
      .toast.task:hover { border-color: var(--tone, var(--line2)); }
      .x { position: absolute; top: 6px; inset-inline-end: 6px; width: 22px; height: 22px; display: grid; place-items: center; padding: 0; border: 0;
        border-radius: var(--radius-sm); background: none; color: var(--text-muted); cursor: pointer; font-size: var(--font-size-md); line-height: 1; }
      .x:hover { background: var(--raise); color: var(--text); }
    `,
  ];

  @state() private toasts: Toast[] = [];
  private next = 0;
  /** The timer that takes each toast away, by its id. */
  private readonly timers = new Map<number, ReturnType<typeof setTimeout>>();

  show(kind: ToastKind, title: string, sub = '', task: OpenTaskDetail | null = null): void {
    const t: Toast = { id: this.next++, kind, title, sub, task, out: false };
    this.toasts = [...this.toasts, t].slice(-MAX);
    this.wait(t.id);
  }

  /** Take toast `id` away after it was shown a while. */
  private wait(id: number): void {
    clearTimeout(this.timers.get(id));
    this.timers.set(
      id,
      setTimeout(() => this.dismiss(id), SHOW_MS),
    );
  }

  /** Take toast `id` away now. */
  private dismiss(id: number): void {
    clearTimeout(this.timers.get(id));
    this.timers.delete(id);
    this.toasts = this.toasts.map((x) => (x.id === id ? { ...x, out: true } : x));
    setTimeout(() => (this.toasts = this.toasts.filter((x) => x.id !== id)), 400);
  }

  /** The pointer is on toast `id`: it stays until the pointer leaves. */
  private hold(id: number): void {
    clearTimeout(this.timers.get(id));
    this.timers.delete(id);
  }

  private open(t: Toast): void {
    if (!t.task) return;
    emit(this, 'ca-open-task', t.task);
    this.dismiss(t.id);
  }

  override disconnectedCallback(): void {
    super.disconnectedCallback();
    for (const t of this.timers.values()) clearTimeout(t);
    this.timers.clear();
  }

  override render() {
    // The toasts as a screen reader hears them: failures at once (`role="alert"`), the others when it is idle (`role="status"`).
    const said = (urgent: boolean) =>
      repeat(
        this.toasts.filter((t) => !t.out && (t.kind === 'failed') === urgent),
        (t) => t.id,
        (t) => html`<p>${t.title}${t.sub ? html`<br />${t.sub}` : nothing}</p>`,
      );
    return html`<div class="sr" role="status" aria-live="polite">${said(false)}</div>
      <div class="sr" role="alert" aria-live="assertive">${said(true)}</div>
      <div aria-hidden="true" style="display:contents">
        ${repeat(
          this.toasts,
          (t) => t.id,
          (t) => html`<div class="toast ${t.out ? 'out' : ''} ${t.task ? 'task' : ''}" data-tone=${t.kind}
            @mouseenter=${() => this.hold(t.id)} @mouseleave=${() => !t.out && this.wait(t.id)} @click=${() => this.open(t)}>
            <span class="ti">${ICON[t.kind]}</span>
            <div><b>${t.title}</b>${t.sub ? html`<span class="sub">${t.sub}</span>` : nothing}</div>
            <button type="button" class="x" tabindex="-1" title=${msg('Close')}
              @click=${(e: Event) => {
                e.stopPropagation();
                this.dismiss(t.id);
              }}>×</button>
          </div>`,
        )}
      </div>`;
  }
}

declare global {
  interface HTMLElementTagNameMap {
    'ca-toasts': CaToasts;
  }
}
