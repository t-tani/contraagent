import type { DefinitionFile, TaskDefinition } from '@contraagent/api';
import { localized, msg, str } from '@lit/localize';
import { LitElement, css, html, nothing, type TemplateResult } from 'lit';
import { customElement, property } from 'lit/decorators.js';
import { unsafeHTML } from 'lit/directives/unsafe-html.js';
import { highlight, mdFile } from '@contraagent/elements/markdown';
import { instructionsHtml, markInstructions } from '../../words/prompt.js';
import { facts as row } from '../../words/format.js';
import { retryTip } from '../../words/attempts.js';
import {
  implementationOfLabel,
  implementationOfTip,
  outputOfText,
  outputOfTip,
  preserveLabel,
  preserveTip,
  retriedExceptionsLabel,
  retriedExceptionsTip,
  retriesLabel,
  retriesText,
} from '../../words/task-definition.js';
import { RememberedSet } from '../../core/memory.js';
import { base, factStyles, prose } from '@contraagent/elements/styles';
import { contractChipStyles } from './contract-parts.js';
import { codeStrings } from '../../words/panels.js';
import '@contraagent/elements/code/define';

const OPEN_FIRST = new Set(['instructions', 'schema', 'agent']);

/** A long path cut from the left to its last two parts (`…/plugins/docs`); the full path goes in a tooltip. */
const tail = (p: string): string => {
  const parts = p.split('/').filter(Boolean);
  return parts.length > 2 ? `…/${parts.slice(-2).join('/')}` : p;
};

/** One fact of a definition: its label and its value. */
type Fact = readonly [label: string, value: string | TemplateResult];

/** The facts, each value after its label; a fact given as `false` is left out. */
const factSpans = (facts: readonly (Fact | false)[]) =>
  facts.filter((f): f is Fact => f !== false).map(([k, v]) => html`<span><i>${k}</i>${v}</span>`);

/** A file's text: its source, highlighted, or its Markdown, rendered; an instructions file's `$unit` and `{{contract}}` picked out in both. */
function fileText(f: DefinitionFile, source: boolean) {
  const instructions = f.part === 'instructions';
  if (source) {
    return html`<pre class="df-text"><code class="hl">${unsafeHTML(instructions ? instructionsHtml(f.text) : highlight(f.text, f.path))}</code></pre>`;
  }
  return unsafeHTML(mdFile(f.text, instructions ? markInstructions : undefined));
}

interface DeclaredContract {
  io: string;
  path: string;
  schema: string;
}

/**
 * What defines one kind of task: its role, plugin, params and output, the
 * contracts it declares, and every file (instructions, the role's agent file,
 * skills, the schema), markdown rendered with a switch to the source.
 */
@customElement('ca-definition')
@localized()
export class CaDefinition extends LitElement {
  static override styles = [
    base,
    prose,
    factStyles,
    contractChipStyles,
    css`
      :host { display: block; }
      .ct-in { display: flex; align-items: center; gap: 10px; padding: 5px 4px; border-top: 1px solid var(--line); }
      .df { border-top: 1px solid var(--line); }
      /* A file: its name opens and closes it (a disclosure button), and a Markdown file has its own toggle beside it. */
      /* Too narrow for the name and the toggle on one line: the toggle goes under the name. */
      .df-hd { padding: 6px 2px; display: flex; flex-wrap: wrap; gap: 4px 10px; align-items: center; }
      .df-sum { flex: 1 1 16em; min-width: 0; display: flex; flex-wrap: wrap; gap: 4px 10px; align-items: center; padding: 0; background: none; border: 0;
        color: inherit; text-align: start; cursor: pointer; }
      .df-sum .jmono { min-width: 0; overflow-wrap: anywhere; }
      .df-tog { flex: none; margin-inline-start: auto; }
      .df-sum::before { content: '▸'; color: var(--text-muted); width: 10px; flex: none; transition: transform 0.15s; }
      .df-sum[aria-expanded='true']::before { transform: rotate(90deg); }
      .py-sig { font-family: var(--mono); font-size: var(--font-size-md); padding: 10px 14px; background: var(--well); border: 1px solid var(--line);
        border-radius: var(--radius-md); overflow-x: auto; white-space: pre; }
      .py-where { margin: 6px 2px 12px; font-family: var(--mono); font-size: var(--font-size-xs); color: var(--text-muted); overflow-wrap: anywhere; }
      .py-where { display: flex; flex-wrap: wrap; gap: 2px 12px; }
      .py-file { color: var(--text-muted); font-family: var(--mono); }
      .py-src { --cae-code-max-height: 520px; --cae-code-mark: var(--status-failed); }
      .py-doc { margin: 0 0 12px; padding: 8px 12px; border-left: 3px solid var(--line2); color: var(--text-2); white-space: pre-wrap; line-height: 1.6; }
      .src { display: grid; grid-template-columns: auto minmax(0, 1fr); background: var(--well); border: 1px solid var(--line);
        border-radius: var(--radius-md); font-family: var(--mono); font-size: var(--font-size-xs); line-height: 1.55; max-height: 520px; overflow: auto; }
      .src pre { margin: 0; padding: 10px 12px; white-space: pre; }
      .src .ln { color: var(--text-muted); text-align: right; user-select: none; border-right: 1px solid var(--line); opacity: 0.7; }
    `,
  ];

  @property({ attribute: false }) definition: TaskDefinition | null = null;
  /** A Python task's source line that raised (journal `raised`), marked in the source; null for none. */
  @property({ attribute: false }) mark: number | null = null;
  /** Remember open files and the rendered/source choice under this id (in the history entry, or the embedded monitor's memory). */
  @property() memory = 'definition';

  private open = new RememberedSet('definition:open', this);
  private source = new RememberedSet('definition:source', this);

  override willUpdate(changed: Map<string, unknown>): void {
    if (changed.has('memory')) {
      this.open = new RememberedSet(`${this.memory}:open`, this);
      this.source = new RememberedSet(`${this.memory}:source`, this);
    }
  }

  override render() {
    const def = this.definition;
    if (!def) {
      return html`<div class="blank"><span class="ic" aria-hidden="true">⌘</span><b>${msg('No definition')}</b></div>`;
    }
    if (def.executor === 'python') return this.python(def);
    const dirs = def.plugin_dirs || [];
    const output =
      def.output_from === 'message'
        ? row(def.output || '', msg('from the final message', { desc: "The task's output is the agent's last message of a session" }))
        : def.output || '';
    const preserve = def.preserve ?? [];
    const validators = def.validators || [];
    const none = msg('none', { id: 'none', desc: 'An empty value' });
    const facts: (Fact | false)[] = [
      !!def.base_kind && [implementationOfLabel(), html`<span class="jmono" title=${implementationOfTip()}>${def.base_kind}</span>`],
      [msg('Role'), def.role || none],
      [
        dirs.length > 1 ? msg('Plugin directories') : msg('Plugin directory'),
        dirs.length ? html`${dirs.map((d, i) => html`${i ? ', ' : ''}<span class="jmono" title=${d}>${tail(d)}</span>`)}` : none,
      ],
      [msg('Parameters'), def.params || none],
      [
        msg('Output', { id: 'definition-output', desc: 'The output file of a task definition' }),
        def.output_of ? html`<span title=${outputOfTip()}>${row(output, outputOfText(def.output_of))}</span>` : output || none,
      ],
      preserve.length > 0 && [preserveLabel(), html`<span class="jmono" title=${preserveTip()}>${preserve.join(', ')}</span>`],
      validators.length > 0 && [msg('Other checks'), validators.join(', ')],
      Array.isArray(def.tools) && def.tools.length === 0 && [msg('Tools', { desc: "The coding agent's tools in a task definition" }), none],
    ];
    const declared = Array.isArray(def['declared']) ? (def['declared'] as DeclaredContract[]) : [];
    // The role file this kind runs as goes first, open; other roles' files are folded.
    const isRole = (f: DefinitionFile) => f.part === 'agent' && !!def.role && f.path.replace(/^.*\//, '') === `${def.role}.md`;
    const files = [...(def.files || [])].sort((a, b) => Number(isRole(b)) - Number(isRole(a)));
    return html`<div class="drv-facts" style="margin-bottom:10px">${factSpans(facts)}</div>
      ${
        declared.length
          ? html`<h4 class="sect-h">${msg('Checked files')}</h4>
            ${declared.map(
              (x) => html`<div class="ct-in">
                <span class="ct-chip">${x.io}</span><span class="jmono">${x.path}</span>
                <span class="meta" title=${msg('The schema the file is checked against')}>${msg(str`Schema ${x.schema}`)}</span>
              </div>`,
            )}`
          : nothing
      }
      ${
        files.length
          ? html`<h4 class="sr">${msg('Files')}</h4>${files.map((f) => this.file(f, isRole(f), !!def.role))}`
          : html`<div class="meta">${msg(html`No files | defined in Python code (<code>TaskAdapter</code>)`)}</div>`
      }`;
  }

  /** A Python task's kind, shown as its function: signature, where it is, docstring, facts, source. */
  private python(def: TaskDefinition) {
    const src = (def.files || []).find((f) => f.part === 'source');
    const first = def.line ?? 1;
    const lines = src ? src.text.replace(/\n$/, '').split('\n').length : 0;
    const retryOn = def.retry_on ?? [];
    const validators = def.validators || [];
    const none = msg('none', { id: 'none', desc: 'An empty value' });
    const facts: (Fact | false)[] = [
      [msg('Parameters'), def.params && def.params !== 'none' ? def.params : none],
      [
        msg('Output', { id: 'definition-output', desc: 'The output file of a task definition' }),
        def.output && def.output !== 'none' ? def.output : none,
      ],
      validators.length > 0 && [msg('Other checks'), validators.join(', ')],
      !!def.retries && [retriesLabel(), html`<span title=${retryTip()}>${retriesText(def.retries)}</span>`],
      !!def.retries &&
        retryOn.length > 0 && [
          retriedExceptionsLabel(),
          html`<span class="jmono" title=${retriedExceptionsTip()}>${retryOn.join(', ')}</span>`,
        ],
    ];
    return html`${def.signature ? html`<div class="py-sig hl">${unsafeHTML(highlight(`def ${def.signature}`, 'python'))}</div>` : nothing}
      <div class="py-where">
        <span>${def.function ?? def.kind}</span>${
          def.file
            ? html`<span class="py-file" title=${def.file}>${def.file.replace(/^.*\//, '')}${def.line ? `:${def.line}` : ''}</span>`
            : nothing
        }
      </div>
      ${def.doc ? html`<div class="py-doc">${def.doc}</div>` : nothing}
      <div class="drv-facts" style="margin-bottom:12px">${factSpans(facts)}</div>
      ${
        src
          ? html`<h4 class="sect-h">${msg('Source')}</h4>
            <cae-code class="py-src" .code=${src.text.replace(/\n$/, '')} language="python" .start=${first} wrap
              .highlight=${this.mark !== null && this.mark >= first && this.mark < first + lines ? [this.mark] : []}
              label=${def.file ?? ''} .strings=${codeStrings()}></cae-code>`
          : nothing
      }`;
  }

  private file(f: DefinitionFile, isRole = false, hasRole = false) {
    const id = `${f.part}|${f.path}`;
    const isMd = /\.md$/i.test(f.path);
    const showSource = !isMd || this.source.has(id);
    // Of the role files, only the one this kind uses opens by default.
    const openFirst = f.part === 'agent' && hasRole ? isRole : OPEN_FIRST.has(f.part);
    const isOpen = this.open.has(id) || (openFirst && !this.open.has(`closed:${id}`));
    const toggle = () => {
      this.open.set(id, !isOpen);
      this.open.set(`closed:${id}`, isOpen);
      this.requestUpdate();
    };
    const flip = () => {
      this.source.set(id, !this.source.has(id));
      this.requestUpdate();
    };
    return html`<div class="df">
      <div class="df-hd">
        <button type="button" class="df-sum" aria-expanded=${isOpen ? 'true' : 'false'} title=${isRole ? msg('Role of this kind') : nothing} @click=${toggle}>
          <span class="sr">${f.part}</span><span class="jmono">${f.path}</span>
        </button>
        ${
          isMd
            ? html`<button type="button" class="df-tog" @click=${flip}>${showSource ? msg('Show rendered') : msg('Show source')}</button>`
            : nothing
        }
      </div>
      ${isOpen ? fileText(f, showSource) : nothing}
    </div>`;
  }
}

declare global {
  interface HTMLElementTagNameMap {
    'ca-definition': CaDefinition;
  }
}
