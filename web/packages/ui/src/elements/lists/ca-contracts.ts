import {
  deriveRun,
  isPython,
  runRelative,
  type ContractRecord,
  type ContractSpec,
  type ContractStatus,
  type JournalRow,
  type Outputs,
  type Plan,
  type TaskOutcome,
} from '@contraagent/api';
import { localized, msg, str } from '@lit/localize';
import { LitElement, css, html, nothing } from 'lit';
import { customElement, property } from 'lit/decorators.js';
import { repeat } from 'lit/directives/repeat.js';
import { emit } from '../../core/events.js';
import { RememberedSet } from '../../core/memory.js';
import type { TaskView } from '../../core/view-route.js';
import { base } from '@contraagent/elements/styles';
import { kindUnit, sentence } from '../../words/format.js';
import { contractStatusLabel, correctionRoundTip, correctionRoundsLabel, notRunText, type Producer } from '../../words/contract.js';
import { contractChip, contractStyles, fieldCheckTable, fileConditions, inputChip } from '../shared/contract-parts.js';

const CT_ORDER: readonly ContractStatus[] = ['invalid', 'refused', 'failed', 'running', 'pending', 'valid'];

const shortPath = (p: string) => p.split('/').slice(-2).join('/');

/** A task as the reader names it: "kind · unit" (a run-scope task: its kind). */
export const taskName = (c: { key: string; kind?: string; unit?: string }): string =>
  kindUnit({ kind: c.kind || c.key, unit: c.unit && c.unit !== c.key ? c.unit : '' });

/** Problems first (the order of `CT_ORDER`), then by task. */
const rank = (s: ContractStatus | null | undefined) => (s ? CT_ORDER.indexOf(s) : CT_ORDER.length);

/** The tasks' keys in the order `localeCompare` puts them, made once. */
const byKey = new Intl.Collator();

/**
 * The files each task must write (`OutputContract`) and read (`InputContract`),
 * problems first, each with the chip of its status, then the passed ones under
 * one chip; each checked field by field against its schema. Links open the
 * task (`ca-open-task`).
 *
 * @fires ca-open-task - `{key, view}`: a link to the task's input, output or transcript
 */
@customElement('ca-contracts')
@localized()
export class CaContracts extends LitElement {
  static override styles = [
    base,
    contractStyles,
    css`
      :host { display: block; container-type: inline-size; }
      .ct-row { display: flex; flex-wrap: wrap; gap: 8px; margin-bottom: 10px; }
      /* the passed outputs: one chip heads them, their rows carry none */
      .passed { margin: 6px 0 0; padding: 10px 0 8px; font: inherit; border-top: 1px solid var(--line); }
      /* the first group heads the panel: no line above it */
      h3 + h4.passed { margin-top: 0; padding-top: 2px; border-top: 0; }
      details.passed-d { margin-top: 6px; border-top: 1px solid var(--line); }
      details.passed-d > summary { cursor: pointer; padding: 10px 0 8px; color: var(--text-muted); }
      details.passed-d > summary:hover { color: var(--accent); }
      details.passed-d > summary > .passed { display: inline-flex; margin: 0 0 0 4px; padding: 0; border-top: 0; vertical-align: middle; }
      details.ct { border-top: 1px solid var(--line); }
      details.ct > summary { list-style: none; cursor: pointer; padding: 7px 4px; display: flex; flex-wrap: wrap; align-items: center; gap: 4px 10px; }
      details.ct > summary > * { min-width: 0; overflow-wrap: anywhere; }
      details.ct > summary::-webkit-details-marker { display: none; }
      details.ct > summary::before { content: '▸'; color: var(--text-muted); width: 10px; transition: transform 0.15s; }
      details.ct[open] > summary::before { transform: rotate(90deg); }
      details.ct > summary:hover { background: var(--raise); border-radius: var(--radius-md); }
      .k-ic { margin-right: 0; }
      .ct-f { margin-left: auto; white-space: nowrap; }
      .ct-body { padding: 4px 10px 14px 24px; }
      @container (max-width: 480px) {
        .ct-body { padding: 4px 0 14px 12px; }
      }
      .ct-links { margin-top: 10px; font-size: var(--font-size-xs); }
      .lead { margin: -4px 0 10px; }
      .one { display: flex; align-items: center; gap: 10px; padding: 7px 4px 7px 24px; border-top: 1px solid var(--line); flex-wrap: wrap; }
      .why { color: var(--text-2); font-size: var(--font-size-xs); }
    `,
  ];

  @property({ attribute: false }) outputs: Outputs | null = null;
  /** The run, to show paths inside its directory short. */
  @property() run = '';
  /** The run's journal: a failed task's card shows why it failed. Optional. */
  @property({ attribute: false }) journal: JournalRow[] = [];
  /** The run's plan: with the journal, what happened to the task that writes a missing input. Optional. */
  @property({ attribute: false }) plan: Plan | null = null;
  private outcomes: ReadonlyMap<string, TaskOutcome> = new Map();
  /** The outputs' rows sorted, each output's writer, and each task's last journal row: for the objects they were made from. */
  private sorted: { outputs: Outputs | null; outs: (readonly [ContractRecord, ContractSpec])[] } | null = null;
  private writers: { outputs: Outputs | null; by: Map<string, readonly [ContractRecord, ContractSpec]> } | null = null;
  private lastRows: { journal: JournalRow[]; by: Map<string, JournalRow> } | null = null;

  /** Which contracts the reader opened, kept across Back and reload. */
  private readonly open = new RememberedSet('contracts:open', this);

  override render() {
    const cs = this.outputs?.contracts ?? [];
    this.outcomes = this.plan ? deriveRun(this.journal, this.plan).outcomes : new Map<string, TaskOutcome>();
    if (!cs.length) {
      return html`<div class="blank">${sentence(msg('no task declares an OutputContract or an InputContract'))}</div>`;
    }
    if (this.sorted?.outputs !== this.outputs) {
      const outs = cs
        .flatMap((c) => (c.outputs ?? []).map((o) => [c, o] as const))
        .sort(([a, x], [b, y]) => rank(x.status) - rank(y.status) || byKey.compare(a.key, b.key));
      this.sorted = { outputs: this.outputs, outs };
    }
    const outs = this.sorted.outs;
    const ins = cs.flatMap((c) => (c.inputs ?? []).map((i) => [c, i] as const));
    const passed = outs.filter(([, o]) => o.status === 'valid');
    // A group per status, worst first, its chip its heading with its count: no row says its status again.
    const groups = [...new Set(outs.map(([, o]) => o.status).filter((st): st is ContractStatus => !!st && st !== 'valid'))].map(
      (st) => [st, outs.filter(([, o]) => o.status === st)] as const,
    );
    const rows = (list: readonly (readonly [ContractRecord, ContractSpec])[]) =>
      repeat(
        list,
        ([c, o]) => `out|${c.key}|${o.path}`,
        ([c, o]) => this.outRow(c, o),
      );
    return html`<div class="g12">
      <section class="panel c12">
        <h3 class=${ins.length ? '' : 'sr'} title=${msg('Files each task must write (OutputContract)')}>${msg('Outputs')}</h3>
        ${groups.map(
          ([st, list]) => html`<h4 class="passed">${contractChip(st, list.length)}</h4>
            <div role="group" aria-label=${contractStatusLabel(st)}>${rows(list)}</div>`,
        )}
        ${rows(outs.filter(([, o]) => !o.status))}
        ${
          passed.length && groups.length
            ? // The files that passed, beside files that did not: one line that opens to them.
              html`<details class="passed-d"><summary><h4 class="passed">${contractChip('valid', passed.length)}</h4></summary>
                <div role="group" aria-label=${contractStatusLabel('valid')}>${rows(passed)}</div></details>`
            : passed.length
              ? html`<h4 class="passed">${contractChip('valid', passed.length)}</h4>
                <div role="group" aria-label=${contractStatusLabel('valid')}>${rows(passed)}</div>`
              : nothing
        }
      </section>
      ${
        ins.length
          ? html`<section class="panel c12">
            <h3 title=${msg('Files each task reads (InputContract)')}>${msg('Inputs')}</h3>
            ${repeat(
              ins,
              ([c, i]) => `in|${c.key}|${i.path}`,
              ([c, i]) => this.inRow(c, i),
            )}
          </section>`
          : nothing
      }
    </div>`;
  }

  private details(id: string, summary: unknown, body: unknown) {
    return html`<details class="ct" ?open=${this.open.has(id)}
      @toggle=${(e: Event) => this.open.set(id, (e.target as HTMLDetailsElement).open)}>
      <summary class="ct-sum">${summary}</summary>
      <div class="ct-body">${body}</div>
    </details>`;
  }

  private link(key: string, view: TaskView, text: string) {
    return html`<a class="lnk" href="#" @click=${(e: Event) => {
      e.preventDefault();
      emit(this, 'ca-open-task', { key, view });
    }}>${text}</a>`;
  }

  private who(c: ContractRecord) {
    const py = isPython(c);
    const kindName = py ? msg('Python task') : msg('Agent task');
    return html`<b class="jmono" title=${`${kindName}\n${c.key}`}>${taskName(c)}</b>`;
  }

  /** Who writes each output file: for naming the task a missing input should have come from. */
  private producerOf = (path: string): Producer | undefined => {
    if (this.writers?.outputs !== this.outputs) {
      // The first task that declares the path, and its first output of it.
      const by = new Map<string, readonly [ContractRecord, ContractSpec]>();
      for (const c of this.outputs?.contracts ?? []) for (const o of c.outputs ?? []) if (!by.has(o.path)) by.set(o.path, [c, o]);
      this.writers = { outputs: this.outputs, by };
    }
    const w = this.writers.by.get(path);
    if (!w) return undefined;
    const [c, o] = w;
    return { name: taskName(c), written: !!o.file.exists, outcome: this.outcomes.get(c.key)?.outcome };
  };

  /** The reason of a task's last journal row (run-relative), when the journal was given. */
  private reasonOf(key: string): string {
    if (this.lastRows?.journal !== this.journal) {
      const by = new Map<string, JournalRow>();
      for (const r of this.journal) by.set(r.key, r);
      this.lastRows = { journal: this.journal, by };
    }
    const r = this.lastRows.by.get(key);
    return r ? runRelative(r.reason, this.run) : '';
  }

  private outRow(c: ContractRecord, o: ContractSpec) {
    // A task that never ran: one line saying why, nothing to open.
    if (o.status === 'refused') {
      return html`<div class="one">
        ${this.who(c)}
        <span class="why">${notRunText(o, this.run, this.producerOf)}</span>
      </div>`;
    }
    const f = o.file;
    const status = o.status;
    const rounds = o.rounds ?? 0;
    const errors = o.errors ?? [];
    const name = taskName(c);
    // The chip says why there is no file; the size column shows a size only when there is one.
    return this.details(
      `out|${c.key}|${o.path}`,
      html`${rounds > 1 ? html`<span class="meta" title=${correctionRoundTip()}>${correctionRoundsLabel(rounds, status === 'valid')}</span>` : nothing}
        ${this.who(c)}
        <span class="jmono jdim ct-path" title=${o.path}>${shortPath(o.path)}</span>
        ${status === 'failed' && this.reasonOf(c.key) ? html`<span class="why">${this.reasonOf(c.key)}</span>` : nothing}
        <span class="meta ct-f">${f.exists ? `${f.size ?? 0} B` : !status ? msg('No file') : nothing}</span>`,
      html`${fileConditions(o, 'output')}
        ${fieldCheckTable(o)}
        ${errors.length ? html`<h4>${msg('Errors')}</h4><pre class="ct-err">${errors.map((e) => runRelative(e, this.run)).join('\n')}</pre>` : nothing}
        <div class="ct-links">
          ${this.link(c.key, 'output', msg(str`${name}: input and output`))}
          ${isPython(c) ? nothing : html`<br />${this.link(c.key, 'transcript', msg(str`${name}: transcript`))}`}
        </div>`,
    );
  }

  private inRow(c: ContractRecord, i: ContractSpec) {
    const f = i.file;
    const ok = !!f.exists;
    return this.details(
      `in|${c.key}|${i.path}`,
      html`${inputChip(i)}
        ${this.who(c)}
        <span class="jmono jdim ct-path" title=${i.path}>${shortPath(i.path)}</span>
        <span class="meta ct-f">${ok ? `${f.size ?? 0} B` : msg('No file')}</span>`,
      html`${fileConditions(i, 'input')}
        ${fieldCheckTable(i)}
        <div class="ct-links">${this.link(c.key, 'input', msg(str`${taskName(c)}: input`))}</div>`,
    );
  }
}

declare global {
  interface HTMLElementTagNameMap {
    'ca-contracts': CaContracts;
  }
}
