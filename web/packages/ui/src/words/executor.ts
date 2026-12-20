// What ran a task, as a small mark before its name: a prompt in a square for an
// agent task, a lambda for a Python task, drawn in lines of the current colour.
import { icon } from '@contraagent/elements/primitives';
import { css, html, type TemplateResult } from 'lit';

/** The mark of who runs a task, 12 × 12 px: a prompt in a square (an agent task) or a lambda (a Python task). */
export const executorMark = (python: boolean): TemplateResult =>
  python
    ? html`<svg viewBox="0 0 12 12" width="12" height="12" fill="none" stroke="currentColor" stroke-width="1.35" stroke-linecap="square"
        aria-hidden="true" focusable="false"><path d="M3.2 2.2h1.4l4.2 7.6M5.7 5.8L3.2 9.8" /></svg>`
    : html`<svg viewBox="0 0 12 12" width="12" height="12" fill="none" stroke="currentColor" stroke-width="1.35" aria-hidden="true" focusable="false">
        <rect x="1" y="1" width="10" height="10" /><path d="M3.5 4.2L5.8 6 3.5 7.8M6.5 8h2.2" stroke-linecap="square" />
      </svg>`;

/**
 * Who ran a task, as a mark (`.k-ic`, `.k-ic.llm` for an agent task, unless `cls`
 * names other classes). With a label, the label is its tooltip and what a screen
 * reader reads; without one, it is hidden from screen readers.
 */
export function executorIcon(python: boolean, label?: string | null, cls?: string): TemplateResult {
  return icon(executorMark(python), label, { cls: cls ?? `k-ic ${python ? '' : 'llm'}` });
}

/** Who ran it (identity, a small cue): `.k-ic` for a Python task, `.k-ic.llm` for an agent task; lines only, no box behind them. */
export const executorIconStyles = css`
  .k-ic { display: inline-grid; place-items: center; width: 14px; height: 14px; margin-right: 7px; flex: none; color: var(--text-muted); }
  .k-ic svg { display: block; }
  .k-ic.llm { color: var(--agent); }
`;
