import { localized, msg } from '@lit/localize';
import { LitElement, css, html, nothing, type PropertyValues } from 'lit';
import { customElement, property, query, state } from 'lit/decorators.js';
import { base } from '@contraagent/elements/styles';
import { statusWord } from '@contraagent/elements/primitives';
import { emit, type NavigateDetail, type OpenTaskDetail } from '../../core/events.js';
import type { Tone } from '../../lib/tone.js';

/** What an item of the search does: open a task beside the view, go to a view or a page, or switch to a run. */
export type PaletteAction = { open: OpenTaskDetail } | { navigate: NavigateDetail } | { run: string };

/** The groups of the search's list, in their order. */
export type PaletteGroup = 'tasks' | 'views' | 'runs';

export interface PaletteItem {
  /** Unique in the list. */
  id: string;
  group: PaletteGroup;
  /** Its name: `kind · unit`, a view's or a run's name. */
  label: string;
  /** A fact after the name: a task's status, the place a view belongs to. */
  sub: string;
  /** A problem's status, which marks the fact; none for a status with nothing to report. */
  tone?: Tone;
  /** The name is an identifier (a task's or a run's), in the code face. */
  code?: boolean;
  /** Listed while nothing is typed: the tasks that run, wait for an answer or failed, the views, the latest runs. */
  first?: boolean;
  /** What the typed words are looked for in, besides the name. */
  more?: string;
  action: PaletteAction;
}

/** The most items of a group shown at once. */
const MOST = 60;

const composing = (e: KeyboardEvent): boolean => e.isComposing || e.keyCode === 229;

/** The items the typed words match (every word, in the name or the words with it), each group in its order: names that start with the words first. */
export function matchItems(items: readonly PaletteItem[], q: string): PaletteItem[] {
  const words = q.toLowerCase().split(/\s+/).filter(Boolean);
  if (!words.length) return items.filter((i) => i.first);
  const out: PaletteItem[] = [];
  for (const group of ['tasks', 'views', 'runs'] as const) {
    const hits = items
      .filter((i) => i.group === group)
      .map((i, n) => ({ i, n, text: `${i.label} ${i.sub} ${i.more ?? ''}`.toLowerCase() }))
      .filter((x) => words.every((w) => x.text.includes(w)))
      .map((x) => ({ ...x, lead: x.i.label.toLowerCase().startsWith(words[0]!) ? 0 : 1 }))
      .sort((a, b) => a.lead - b.lead || a.n - b.n)
      .slice(0, MOST)
      .map((x) => x.i);
    out.push(...hits);
  }
  return out;
}

/**
 * The search of the monitor (Ctrl K, ⌘K): one field over the run's tasks (by
 * name, status or cause), its views, the pages and the runs. While nothing is
 * typed it lists the tasks that run, wait for an answer or failed, the views and
 * the latest runs. A modal dialog: the arrow keys move through the list, Enter
 * picks, Escape or a click outside closes.
 *
 * @fires ca-open-task - `{key, view?}`: a task was picked
 * @fires ca-navigate - a view or a page was picked
 * @fires ca-select-run - `{run}`: a run was picked
 * @fires ca-close - the search closed
 */
@customElement('ca-command-palette')
@localized()
export class CaCommandPalette extends LitElement {
  static override styles = [
    base,
    css`
      :host { display: contents; }
      dialog { width: min(620px, calc(100vw - 24px)); max-height: min(70dvh, 620px); margin: 12dvh auto auto; padding: 0;
        display: flex; flex-direction: column; background: var(--panel); color: var(--text); border: 1px solid var(--line2); border-radius: var(--radius-lg);
        box-shadow: 0 24px 56px color-mix(in srgb, var(--shadow) 60%, transparent); font: var(--font-size-sm) / 1.5 var(--sans); overflow: hidden; }
      dialog:not([open]) { display: none; }
      dialog::backdrop { background: color-mix(in srgb, var(--shadow) 35%, transparent); }
      .field { display: flex; align-items: center; gap: 8px; padding: 0 12px; border-bottom: 1px solid var(--line); }
      .field svg { width: 16px; height: 16px; flex: none; color: var(--text-muted); }
      input { flex: 1 1 auto; min-width: 0; height: 44px; border: 0; background: none; color: var(--text); font: inherit; font-size: var(--font-size-md); }
      input:focus-visible { outline: none; }
      .list { overflow: auto; padding: 4px 6px 8px; overscroll-behavior: contain; }
      .group { font-size: var(--font-size-xs); font-weight: 600; color: var(--text-muted); padding: 10px 8px 4px; }
      .item { display: flex; align-items: baseline; gap: 10px; padding: 6px 8px; border-radius: var(--radius-md); cursor: pointer; min-width: 0; }
      .item.kb { background: var(--raise); }
      .nm { flex: 0 1 auto; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; color: var(--text); }
      .nm.code { font-family: var(--mono); font-size: var(--font-size-xs); }
      .sub { flex: 1 1 auto; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; font-size: var(--font-size-xs); color: var(--text-muted); }
      .blank { padding: 16px 10px; color: var(--text-muted); }
      .keys { display: flex; gap: 14px; padding: 6px 12px; border-top: 1px solid var(--line); font-size: var(--font-size-xs); color: var(--text-muted); }
      kbd { font: inherit; }
      @media (forced-colors: active) {
        .item.kb { outline: 2px solid Highlight; outline-offset: -2px; }
      }
      @media (pointer: coarse) {
        input { font-size: max(1rem, var(--font-size-md)); }
        .item { padding-block: 10px; }
        .keys { display: none; }
      }
    `,
  ];

  /** Every item that can be searched. */
  @property({ attribute: false }) items: readonly PaletteItem[] = [];
  @property({ type: Boolean, reflect: true }) open = false;

  @state() private q = '';
  @state() private kb = 0;
  @query('dialog') private dialog!: HTMLDialogElement;
  @query('input') private input!: HTMLInputElement;

  protected override updated(changed: PropertyValues<this>): void {
    if (!changed.has('open')) return;
    if (this.open && !this.dialog.open) {
      this.q = '';
      this.kb = 0;
      this.dialog.showModal();
      this.input.focus();
    } else if (!this.open && this.dialog.open) this.dialog.close();
  }

  private close(): void {
    emit(this, 'ca-close', {});
  }

  private pick(item: PaletteItem): void {
    this.close();
    const a = item.action;
    if ('open' in a) emit(this, 'ca-open-task', a.open);
    else if ('navigate' in a) emit(this, 'ca-navigate', a.navigate);
    else emit(this, 'ca-select-run', { run: a.run });
  }

  private onKey(e: KeyboardEvent, shown: PaletteItem[]): void {
    if (composing(e)) return;
    if (e.key === 'ArrowDown') this.kb = Math.min(shown.length - 1, this.kb + 1);
    else if (e.key === 'ArrowUp') this.kb = Math.max(0, this.kb - 1);
    else if (e.key === 'Enter') {
      e.preventDefault();
      const item = shown[this.kb];
      if (item) this.pick(item);
      return;
    } else return;
    e.preventDefault();
    void this.updateComplete.then(() => this.renderRoot.querySelector('.item.kb')?.scrollIntoView({ block: 'nearest' }));
  }

  private heading(g: PaletteGroup): string {
    switch (g) {
      case 'tasks':
        return msg('Tasks', { id: 'tab-tasks', desc: 'Tab: the list of tasks' });
      case 'views':
        return msg('Views', { desc: 'The label of the list of tabs: Overview, Tasks, History, ...' });
      case 'runs':
        return msg('Runs', { id: 'search-runs', desc: 'The search’s group of runs' });
    }
  }

  override render() {
    const shown = matchItems(this.items, this.q);
    const kb = Math.min(this.kb, shown.length - 1);
    let i = 0;
    const groups = (['tasks', 'views', 'runs'] as const)
      .map((g) => [g, shown.filter((s) => s.group === g)] as const)
      .filter(([, list]) => list.length);
    return html`<dialog aria-label=${msg('Search')} @close=${() => this.open && this.close()}
      @click=${(e: MouseEvent) => e.target === this.dialog && this.close()}>
      <div class="field">
        <svg viewBox="0 0 16 16" aria-hidden="true"><g fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round"><circle cx="7" cy="7" r="4.5" /><path d="M10.5 10.5 14 14" /></g></svg>
        <input type="search" placeholder=${msg('Search tasks, views and runs')} aria-label=${msg('Search tasks, views and runs')}
          autocomplete="off" autocapitalize="off" spellcheck="false" .value=${this.q}
          role="combobox" aria-expanded="true" aria-controls="items" aria-autocomplete="list" aria-activedescendant=${kb >= 0 ? `item-${kb}` : nothing}
          @input=${(e: Event) => {
            this.q = (e.target as HTMLInputElement).value;
            this.kb = 0;
          }}
          @keydown=${(e: KeyboardEvent) => this.onKey(e, shown)} />
      </div>
      <div class="list" @mousedown=${(e: MouseEvent) => e.preventDefault()}>
        ${
          shown.length
            ? html`<div id="items" role="listbox" aria-label=${msg('Search')}>
              ${groups.map(
                ([g, list]) => html`<div role="group" aria-label=${this.heading(g)}>
                  <div class="group" aria-hidden="true">${this.heading(g)}</div>
                  ${list.map((item) => {
                    const n = i++;
                    return html`<div class="item ${n === kb ? 'kb' : ''}" id="item-${n}" role="option" aria-selected=${n === kb ? 'true' : 'false'}
                      @click=${() => this.pick(item)} @mousemove=${() => n !== this.kb && (this.kb = n)}>
                      <span class="nm ${item.code ? 'code' : ''}">${item.label}</span>
                      ${item.sub ? html`<span class="sub">${item.tone ? statusWord({ text: item.sub, tone: item.tone }) : item.sub}</span>` : nothing}
                    </div>`;
                  })}
                </div>`,
              )}
            </div>`
            : html`<div class="blank">${msg('No matches')}</div>`
        }
      </div>
      <div class="keys" aria-hidden="true"><span><kbd>↑↓</kbd> ${msg('Move')}</span><span><kbd>Enter</kbd> ${msg('Open')}</span><span><kbd>Esc</kbd> ${msg('Close')}</span></div>
    </dialog>`;
  }
}

declare global {
  interface HTMLElementTagNameMap {
    'ca-command-palette': CaCommandPalette;
  }
}
