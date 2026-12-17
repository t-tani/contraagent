// The definition pane of `ca-task-view`: the task's kind, as `ca-definition` shows it.
import { html, type TemplateResult } from 'lit';
import '../../shared/ca-definition.js';
import type { TaskContext } from '../context.js';

/** The definition, with the line of a Python task's source its last attempt raised on marked, when that is the source's file. */
export function definitionPane(c: TaskContext): TemplateResult {
  const def = c.detail.definition ?? null;
  const raised = c.detail.rows[c.detail.rows.length - 1]?.raised;
  const mark = raised?.file && raised.file === def?.file && typeof raised.line === 'number' ? raised.line : null;
  return html`<ca-definition .definition=${def} .mark=${mark} memory="task-definition"></ca-definition>`;
}
