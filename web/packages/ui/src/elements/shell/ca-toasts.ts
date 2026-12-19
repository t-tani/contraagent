import { isBad, result, runRelative, type JournalRow, type Plan } from '@contraagent/api';
import { msg, str } from '@lit/localize';
import { LitElement, css, html, nothing } from 'lit';
import { customElement, state } from 'lit/decorators.js';
import { repeat } from 'lit/directives/repeat.js';
import { base } from '@contraagent/elements/styles';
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
  out: boolean;
}

/**
 * The toast for a journal row that just arrived, for a reader away from the overview: a failed
 * attempt only, by its task's name, the word the timeline gives it and its reason; null for any
 * other row, which the timeline shows as it comes.
 */
export function rowToast(row: JournalRow, run: string): [kind: ToastKind, title: string, sub: string] | null {
  if (!isBad(row) || row.stop === 'invalid_input') return null;
  return [
    'failed',
    msg(str`${kindUnit(row)}: ${outcomeLabel('failed')}`),
    runRelative(row.reason || stopLabel(row.stop), run).slice(0, 110),
  ];
}

/** The toast for the end of the run the monitor shows: its name and how it went, as the overview's state says it. */
export function endToast(run: string, plan: Plan): [kind: ToastKind, title: string, sub: string] {
  const r = result(plan);
  return [r.failed ? 'failed' : r.left || r.notStarted ? 'attention' : 'done', msg(str`${run}: ${endedWords(plan)}`), ''];
}

const ICON: Record<ToastKind, string> = { done: '✓', failed: '✕', attention: '◌' };
const SHOW_MS = 5200;
const MAX = 4;

/**
 * Short messages in a corner (toasts): what a reader away from the overview would miss, a
 * failed attempt and the end of the run; each leaves on its own after a few seconds. A screen
 * reader hears each one: a failure at once, the others when it is idle.
 */
@customElement('ca-toasts')
export class CaToasts extends LitElement {
  static override styles = [
    base,
    css`
      :host { position: fixed; right: 18px; bottom: 18px; display: flex; flex-direction: column; gap: 8px; z-index: 60; pointer-events: none; }
      .toast { pointer-events: auto; min-width: 240px; max-width: 380px; padding: 10px 14px; border-radius: var(--radius-lg);
        background: var(--panel2); border: 1px solid var(--line2); box-shadow: 0 12px 32px color-mix(in srgb, var(--shadow) 50%, transparent);
        display: flex; gap: 10px; align-items: flex-start; animation: toast-in 0.35s var(--ease) both; }
      .toast.out { animation: toast-out 0.35s var(--ease) both; }
      .ti { font-size: var(--font-size-lg); line-height: 1.2; }
      b { display: block; font-size: var(--font-size-sm); }
      span.sub { font-size: var(--font-size-xs); color: var(--text-muted); }
      .ti { color: var(--text-muted); }
      .toast[data-tone] .ti { color: var(--tone); }
      .toast[data-tone='failed'], .toast[data-tone='attention'] { border-color: color-mix(in srgb, var(--tone) 50%, var(--line2)); }
    `,
  ];

  @state() private toasts: Toast[] = [];
  private next = 0;

  show(kind: ToastKind, title: string, sub = ''): void {
    const t: Toast = { id: this.next++, kind, title, sub, out: false };
    this.toasts = [...this.toasts, t].slice(-MAX);
    setTimeout(() => {
      this.toasts = this.toasts.map((x) => (x.id === t.id ? { ...x, out: true } : x));
      setTimeout(() => (this.toasts = this.toasts.filter((x) => x.id !== t.id)), 400);
    }, SHOW_MS);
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
          (t) => html`<div class="toast ${t.out ? 'out' : ''}" data-tone=${t.kind}>
            <span class="ti">${ICON[t.kind]}</span>
            <div><b>${t.title}</b>${t.sub ? html`<span class="sub">${t.sub}</span>` : nothing}</div>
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
