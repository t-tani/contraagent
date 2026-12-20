// What ran a task, as a small mark before its name: a prompt in a square for an
// agent task, a lambda for a Python task, drawn in lines of the current colour.
import { lambdaIcon, promptIcon } from '@contraagent/elements/graph';
import { icon } from '@contraagent/elements/primitives';
import { css, type TemplateResult } from 'lit';

/** The mark of who runs a task, 12 × 12 px: a prompt in a square (an agent task) or a lambda (a Python task), as the graph draws them. */
export const executorMark = (python: boolean): TemplateResult => (python ? lambdaIcon() : promptIcon());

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
