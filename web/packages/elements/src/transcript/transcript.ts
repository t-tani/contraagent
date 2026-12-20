import { LitElement, html, nothing, svg, type PropertyValues, type TemplateResult } from 'lit';
import { property, query, state } from 'lit/decorators.js';
import { keyed } from 'lit/directives/keyed.js';
import { repeat } from 'lit/directives/repeat.js';
import { unsafeHTML } from 'lit/directives/unsafe-html.js';
import { emit } from '../core/events.js';
import { withDefaults } from '../core/strings.js';
import { toneAttr } from '../core/tone.js';
import { base, prose } from '../styles/index.js';
import { copyButton, type Copied } from './copy.js';
import { FollowScroll } from './follow-scroll.js';
import { groupCalls, type CallGroup, type Entry } from './groups.js';
import { eventMark, verdictMark } from './marks.js';
import { transcriptStyles } from './styles.js';
import { toolCard, type CardHost } from './tool-card.js';
import {
  DEFAULT_TRANSCRIPT_STRINGS,
  type ToolCard,
  type TranscriptDetail,
  type TranscriptItem,
  type TranscriptMemory,
  type TranscriptSection,
  type TranscriptStrings,
  type TranscriptTag,
} from './types.js';

const reducedMotion = (): boolean => globalThis.matchMedia?.('(prefers-reduced-motion: reduce)').matches ?? false;

/** How long an item that just arrived keeps its tint. */
const FRESH_MS = 1500;
/** How long a copy button says what became of the copy. */
const COPIED_MS = 1500;
/** The id under which `memory` keeps the switch that opens every group. */
const ALL_GROUPS = 'groups';

/** A chevron that points down, and right while `closed`. */
const chevron = html`<svg class="chev" width="10" height="10" viewBox="0 0 10 10" aria-hidden="true" focusable="false">
  ${svg`<path d="M2,3.5 L5,6.5 L8,3.5" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"></path>`}
</svg>`;

/**
 * A conversation with an agent, in sections (one session each), on one line
 * of time: the session's start with who ran it and its folded texts, then its
 * messages, reasoning, lines of the agent's log and collapsible tool calls (a
 * web search lists the pages it returned as links), each with a mark on the
 * line; three or more calls in a row that only read fold into one line. Above
 * two sections, a picker shows one at a time; the latest is followed unless
 * `shown` names another. While `live`, the end of the latest section says what
 * runs now and for how long. While the reader is at the bottom, new content
 * scrolls into view; once they scroll up, it stays, and a button counts what
 * arrived below. A new section that starts while they read the latest one
 * keeps the one they read on screen, and the button names the new one.
 *
 * Give it a new element (or set `loading` until the content arrives) for
 * another transcript: what the reader opened and where they were belong to one
 * transcript, kept in `memory`. It draws times with `<cae-elapsed>`, which
 * `@contraagent/elements/transcript/define` registers with it.
 *
 * @tagname cae-transcript
 * @fires cae-section-change - `{index}`: the reader picked a section (null: the latest)
 * @fires cae-section-shown - `{index}`: the section on screen changed (-1: none)
 * @fires cae-load-earlier - the reader asked for the content before `earlier`
 * @csspart picker - the section picker
 * @csspart section - the section shown
 * @csspart tag - a fact at the head of the section
 * @csspart bubble - a prompt, an answer, reasoning or an event
 * @csspart line - a line of the agent's log
 * @csspart tool - a tool call
 * @csspart tool-body - an open tool call's body
 * @csspart verdict - how the section ended (`footer`)
 */
export class CaeTranscript extends LitElement {
  static override styles = [base, prose, transcriptStyles];

  @property({ attribute: false }) sections: readonly TranscriptSection[] = [];
  /** The section to show, 0-based; null follows the latest. */
  @property({ attribute: false }) shown: number | null = null;
  /** The transcript is still being written: its end says what runs; a tool call with no result is running, not interrupted. */
  @property({ type: Boolean }) live = false;
  /** Lines before the content that are not loaded: above 0, a button asks for them (`cae-load-earlier`). */
  @property({ type: Number }) earlier = 0;
  /** The content has not arrived yet: the reader's position is restored once it has. */
  @property({ type: Boolean }) loading = false;
  /** How much the transcript holds, for the count of what arrived below; by default its sections and items. */
  @property({ attribute: false }) count: number | null = null;
  /** `full`; `tabs`: only the section picker; `none`: hidden. */
  @property({ reflect: true }) mode: 'full' | 'tabs' | 'none' = 'full';
  /** Where the open tool cards and groups and the scroll position are kept. */
  @property({ attribute: false }) memory: TranscriptMemory | null = null;
  /** Markdown to safe HTML (the text escaped), for answers and reasoning; without it they show as plain text. */
  @property({ attribute: false }) markdown: ((text: string) => string) | null = null;
  /** Draws an open prose detail (a prompt); by default as `markdown`. */
  @property({ attribute: false }) renderDetail: ((detail: TranscriptDetail) => unknown) | null = null;
  @property({ attribute: false }) strings: Partial<TranscriptStrings> = {};

  @state() private bulk = true;
  @state() private unseen = 0;
  /** A section kept on screen while the reader reads it and a new one starts (`shown` still says "latest"). */
  @state() private pinned: number | null = null;
  /** The card `reveal` asked for: scrolled to once it is drawn. */
  @state() private revealed = '';
  /** The failed call the reader moved to last, from 1; 0 before any. */
  @state() private failedAt = 0;
  @state() private copied: Copied | null = null;
  private revealPending = false;

  @query('.scroller') private scroller?: HTMLElement;
  private readonly follow = new FollowScroll(() => this.scroller);
  private started = false;
  private total = 0;
  /** The next `sections` is the content again, from further back (`cae-load-earlier`). */
  private reloading = false;
  /** Where the reader was when they asked for earlier content: put back once it has arrived. */
  private anchor: { height: number; top: number } | null = null;
  /** The lines asked for while they are on their way: the button stays, so nothing moves before they arrive. */
  private asked = 0;
  private reanchor = false;
  private lastShown = -1;
  /** When each item arrived while the reader watched (epoch ms); 0 for those there from the start. */
  private readonly arrivals = new Map<string, number>();
  /** When the content last grew while the reader watched (epoch ms); 0 before. */
  private lastArrival = 0;
  private copiedTimer: ReturnType<typeof setTimeout> | undefined;
  private readonly opened = new Set<string>();
  private readonly folds = new Set<string>();
  private readonly openDetails = new Set<string>();
  private readonly mdCache = new Map<string, { raw: string; html: string }>();
  private grouped: { items: readonly TranscriptItem[]; entries: Entry[] } | null = null;

  constructor() {
    super();
    this.addEventListener('keydown', (e) => this.onKey(e));
  }

  /** The section on screen, 0-based; -1 with none. */
  get shownIndex(): number {
    const n = this.sections.length;
    if (!n) return -1;
    const want = this.shown ?? this.pinned ?? n - 1;
    return Math.max(0, Math.min(n - 1, want));
  }

  /**
   * Opens the tool card `id` and scrolls it into view once its section is shown.
   * Returns that section's index (the host shows it), or -1 when no section has the card.
   */
  reveal(id: string): number {
    const i = this.sections.findIndex((s) => s.items.some((it) => it.id === id));
    if (i < 0) return -1;
    this.setOpen(id, true);
    const group = groupCalls(this.sections[i]!.items).find((e) => e.type === 'group' && e.cards.some((c) => c.id === id));
    if (group) this.setOpen(group.id, true);
    this.pinned = null;
    this.revealed = id;
    this.revealPending = true;
    this.requestUpdate();
    return i;
  }

  override disconnectedCallback(): void {
    super.disconnectedCallback();
    clearTimeout(this.copiedTimer);
  }

  private onLatest(): boolean {
    const n = this.sections.length;
    return n < 2 || this.shownIndex === n - 1;
  }

  private isOpen(id: string): boolean {
    return this.memory ? this.memory.isOpen(id) : this.opened.has(id);
  }

  private setOpen(id: string, open: boolean): void {
    if (this.memory) this.memory.setOpen(id, open);
    else if (open) this.opened.add(id);
    else this.opened.delete(id);
  }

  private toggleOpen(id: string): void {
    this.setOpen(id, !this.isOpen(id));
    this.requestUpdate();
  }

  protected override willUpdate(changed: PropertyValues<this>): void {
    const total = this.count ?? this.sections.reduce((n, s) => n + 1 + s.items.length, 0);
    let reload = false;
    if (changed.has('sections') || changed.has('earlier')) {
      const was = changed.has('sections') ? (changed.get('sections')?.length ?? 0) : this.sections.length;
      // The content from further back is in once the lines before it change (a live page may come first).
      if (this.reloading && changed.has('earlier')) {
        // The content from further back: the same transcript, with more before what was shown.
        reload = true;
        this.reloading = false;
        this.asked = 0;
        this.reanchor = true;
        this.lastShown = -1;
        this.total = total;
        // its items are named anew: when any of them arrived is not known
        this.arrivals.clear();
        if (this.pinned !== null) this.pinned = Math.max(0, this.pinned + this.sections.length - was);
      } else if (
        changed.has('sections') &&
        was &&
        this.sections.length > was &&
        this.shown === null &&
        this.pinned === null &&
        !this.follow.stick &&
        !this.bulk
      ) {
        // A new section while the reader is scrolled up in the latest one: keep showing the one being read.
        this.pinned = was - 1;
      }
    }
    if (this.shownIndex !== this.lastShown) this.failedAt = 0;
    if (this.loading) return;
    const first = !this.started;
    if (first || changed.has('sections')) this.noteArrivals(first || reload);
    if (first) {
      this.started = true;
      this.total = total;
      void this.afterFirst();
    } else if (total !== this.total) {
      const n = total - this.total;
      this.total = total;
      if (n > 0) {
        this.lastArrival = Date.now();
        void this.updateComplete.then(() => {
          // New content glides into view, as a log does; at once with reduced motion.
          if (this.follow.stick && this.onLatest()) this.follow.toBottom(!reducedMotion());
          else this.unseen += n;
        });
      }
    }
  }

  /** Notes when each item first arrived: now, or 0 for those there from the start (`quiet`). */
  private noteArrivals(quiet: boolean): void {
    const now = quiet ? 0 : Date.now();
    for (const sec of this.sections) for (const it of sec.items) if (!this.arrivals.has(it.id)) this.arrivals.set(it.id, now);
  }

  private fresh(id: string): boolean {
    const t = this.arrivals.get(id);
    return !!t && Date.now() - t < FRESH_MS;
  }

  /** The first content is drawn, then the reader is put back where they were. */
  private async afterFirst(): Promise<void> {
    await this.updateComplete;
    await this.follow.restore(this.memory?.scroll(), () => !this.isConnected);
    requestAnimationFrame(() => (this.bulk = false));
  }

  private onScroll(): void {
    const at = this.follow.read();
    if (!at) return;
    if (this.follow.stick && this.onLatest()) this.unseen = 0;
    if (this.follow.restored) this.memory?.setScroll(at);
  }

  /** End, while something arrived below or in a newer section: back to the live end. */
  private onKey(e: KeyboardEvent): void {
    if (e.isComposing || e.keyCode === 229) return;
    if (e.key !== 'End' || e.altKey || e.ctrlKey || e.metaKey || e.shiftKey || !this.unseen) return;
    e.preventDefault();
    this.toLatest();
  }

  protected override updated(changed: PropertyValues<this>): void {
    const shown = this.shownIndex;
    if (shown !== this.lastShown) {
      const before = this.lastShown;
      this.lastShown = shown;
      if (before !== -1 && this.follow.restored) {
        this.follow.toBottom();
        // Another section in place of the one shown: it fades in once, the list as a whole.
        if (!reducedMotion()) this.scroller?.animate?.([{ opacity: 0.25 }, { opacity: 1 }], { duration: 240, easing: 'ease-out' });
      }
      emit(this, 'cae-section-shown', { index: shown });
    }
    const sc = this.scroller;
    if (this.reanchor) {
      // The content from further back arrived above: the line the reader looked at stays where it was.
      this.reanchor = false;
      const a = this.anchor;
      this.anchor = null;
      if (sc && a) sc.scrollTop = a.top + (sc.scrollHeight - a.height);
    }
    const prevMode = changed.get('mode');
    // Shown again after another view: back to where the reader was.
    if (prevMode && prevMode !== 'full' && this.mode === 'full') this.follow.reshow();
    if (this.revealPending) {
      const card = this.renderRoot.querySelector<HTMLElement>(`[data-card="${CSS.escape(this.revealed)}"]`);
      if (card && this.mode === 'full') {
        this.revealPending = false;
        this.follow.stick = false;
        card.scrollIntoView({ block: 'center' });
      }
    }
  }

  private pick(i: number): void {
    this.pinned = null;
    emit(this, 'cae-section-change', { index: i === this.sections.length - 1 ? null : i });
  }

  private toLatest(): void {
    const n = this.sections.length;
    if (n > 1 && this.shownIndex !== n - 1) {
      this.pinned = null;
      if (this.shown !== null) emit(this, 'cae-section-change', { index: null });
    }
    // The button goes once it is pressed: the focus stays in the transcript.
    if (this.shadowRoot?.activeElement?.classList.contains('newer')) this.scroller?.focus({ preventScroll: true });
    this.follow.stick = true;
    this.unseen = 0;
    void this.updateComplete.then(() => this.follow.toBottom(true));
  }

  private loadEarlier(): void {
    const sc = this.scroller;
    if (this.reloading) return;
    this.anchor = sc ? { height: sc.scrollHeight, top: sc.scrollTop } : null;
    this.asked = this.earlier;
    this.reloading = true;
    emit(this, 'cae-load-earlier', {});
  }

  /** The next failed tool call below the middle of the view (else the first), scrolled to and focused. */
  private nextFailed(): void {
    const sc = this.scroller;
    const cards = [...this.renderRoot.querySelectorAll<HTMLElement>('.toolcard.err')];
    if (!sc || !cards.length) return;
    const middle = sc.getBoundingClientRect().top + sc.clientHeight / 2;
    let i = cards.findIndex((c, k) => k !== this.failedAt - 1 && c.getBoundingClientRect().top > middle);
    if (i < 0) i = this.failedAt % cards.length;
    this.failedAt = i + 1;
    this.follow.stick = false;
    const card = cards[i]!;
    card.scrollIntoView({ block: 'center', behavior: reducedMotion() ? 'auto' : 'smooth' });
    card.querySelector<HTMLElement>('.th')?.focus({ preventScroll: true });
  }

  private copy(key: string, text: string): void {
    void (async () => {
      let ok = true;
      try {
        // No clipboard on a page that is not served over https (or from this machine): the read of `clipboard` throws.
        await navigator.clipboard.writeText(text);
      } catch {
        ok = false;
      }
      this.copied = { key, ok };
      clearTimeout(this.copiedTimer);
      this.copiedTimer = setTimeout(() => (this.copied = null), ok ? COPIED_MS : COPIED_MS * 2);
    })();
  }

  /** The section's items with its runs of calls that only read as groups: made again only for other items. */
  private entriesOf(sec: TranscriptSection): Entry[] {
    if (this.grouped?.items !== sec.items) this.grouped = { items: sec.items, entries: groupCalls(sec.items) };
    return this.grouped.entries;
  }

  override render() {
    const s = withDefaults(DEFAULT_TRANSCRIPT_STRINGS, this.strings);
    const sections = this.sections;
    const shown = this.shownIndex;
    const section = sections[shown];
    const entries = section ? this.entriesOf(section) : [];
    const cards: CardHost = {
      s,
      live: this.live,
      revealed: this.revealed,
      folds: this.folds,
      copied: this.copied,
      copy: (key, text) => this.copy(key, text),
      isOpen: (id) => this.isOpen(id),
      toggle: (id) => this.toggleOpen(id),
      arrived: (id) => this.arrivals.get(id) ?? 0,
      fresh: (id) => this.fresh(id),
      requestUpdate: () => this.requestUpdate(),
    };
    const said = this.copied ? (this.copied.ok ? s.copied : s.notCopied) : '';
    return html`${this.renderBar(sections, shown, entries, s)}
      <div class="scroller" tabindex="0" @scroll=${() => this.onScroll()}>
        ${
          this.earlier || this.asked
            ? html`<div class="earlier"><button type="button" class="back" aria-disabled=${this.asked ? 'true' : nothing}
                @click=${() => this.loadEarlier()}>${s.loadEarlier(this.earlier || this.asked)}</button></div>`
            : nothing
        }
        ${section ? keyed(section.id, this.renderSection(section, entries, shown === sections.length - 1, s, cards)) : nothing}
        ${!section && this.live ? html`<div class="spine">${this.liveRow(null, s)}</div>` : nothing}
      </div>
      ${
        this.unseen
          ? html`<button type="button" class="newer" @click=${() => this.toLatest()}>
            ${this.onLatest() ? s.newBelow(this.unseen) : s.newSection(sections[sections.length - 1]?.title ?? '')}</button>`
          : nothing
      }
      <span class="sr" role="status">${said}</span>`;
  }

  /** Above the content: the section picker, and for the section shown its failed calls and the switch for its groups. */
  private renderBar(sections: readonly TranscriptSection[], shown: number, entries: readonly Entry[], s: TranscriptStrings) {
    const section = sections[shown];
    const failed = section?.items.filter((it) => it.type === 'tool' && it.status === 'error').length ?? 0;
    const groups = entries.some((e) => e.type === 'group');
    const picker = sections.length > 1;
    if (!picker && !failed && !groups) return nothing;
    const all = this.isOpen(ALL_GROUPS);
    return html`<div class="bar">
      ${picker ? this.renderPicker(sections, shown, s) : nothing}
      ${
        failed || groups
          ? html`<div class="tools">
            ${
              failed
                ? html`<span class="fails" id="fails"><span class="x" aria-hidden="true">✕</span>${s.failedCalls(failed, this.failedAt)}</span>
                  <button type="button" class="tbtn" aria-describedby="fails" @click=${() => this.nextFailed()}>${s.showNext}</button>`
                : nothing
            }
            ${
              groups
                ? html`<button type="button" class="tbtn all" aria-expanded=${all ? 'true' : 'false'} @click=${() => this.toggleOpen(ALL_GROUPS)}>
                  ${chevron}${all ? s.collapseGroups : s.expandGroups}</button>`
                : nothing
            }
          </div>`
          : nothing
      }
    </div>`;
  }

  private renderPicker(sections: readonly TranscriptSection[], shown: number, s: TranscriptStrings) {
    // The buttons say what they pick: the picker's name is for screen readers, its tooltip on the group.
    return html`<div class="rounds" role="group" aria-label=${s.sections} title=${s.sectionsTip || nothing} part="picker">
      ${sections.map((sec, i) => {
        const v = sec.verdict;
        return html`<button type="button" class="stab ${i === shown ? 'sel' : ''}" title=${v?.tip || nothing} aria-pressed=${i === shown}
          @click=${() => this.pick(i)}>
          ${v ? html`<span class="mk ${v.tone === 'done' ? 'ok' : 'bad'}" aria-hidden="true">${v.tone === 'done' ? '✓' : '✕'}</span><span class="sr">${v.text}</span>` : nothing}${sec.title}
          ${sec.facts?.length ? html` <span class="stab-m">${sec.facts.join(', ')}</span>` : nothing}
          ${sec.active ? html`<span class="dot" data-tone="running"></span>` : nothing}
        </button>`;
      })}
    </div>`;
  }

  private renderSection(sec: TranscriptSection, entries: readonly Entry[], isLast: boolean, s: TranscriptStrings, cards: CardHost) {
    const f = sec.footer;
    const all = this.isOpen(ALL_GROUPS);
    return html`<div class="spine" part="section">
      ${sec.tags?.length || sec.details?.length ? this.renderHead(sec, s) : nothing}
      ${repeat(
        entries,
        (e) => e.id,
        (e) => (e.type === 'group' ? this.renderGroup(e, all, s, cards) : this.renderItem(e, s, cards)),
      )}
      ${
        f
          ? html`<div class="row verdict" part="verdict" data-tone=${toneAttr(f.tone)}>
            <span class="gut" aria-hidden="true"><i class="mk">${verdictMark(f.tone === 'done')}</i></span>
            <div class="bd"><b>${f.title}</b>${
              f.list?.length
                ? html`<ul>${f.list.map((e) => html`<li>${e}</li>`)}</ul>`
                : f.note
                  ? html`<span class="meta">${f.note}</span>`
                  : nothing
            }</div>
          </div>`
          : nothing
      }
      ${isLast && this.live ? this.liveRow(sec, s) : nothing}
    </div>`;
  }

  /** The session's start: who ran it, as facts, and its folded texts, each opening under the line. */
  private renderHead(sec: TranscriptSection, s: TranscriptStrings) {
    const details = sec.details ?? [];
    const open = details.map((d) => this.openDetails.has(`${sec.id}:${d.id}`));
    return html`<div class="row head">
      <span class="gut" aria-hidden="true"><i class="mk"></i></span>
      <div class="hb">
        <div class="hline">
          ${(sec.tags ?? []).map((t) => this.fact(t))}
          ${details.map(
            (
              d,
              i,
            ) => html`<button type="button" class="dtog" aria-expanded=${open[i] ? 'true' : 'false'} aria-controls=${open[i] ? `detail-${i}` : nothing}
              @click=${() => this.toggleDetail(`${sec.id}:${d.id}`)}>${chevron}${d.summary}</button>`,
          )}
        </div>
        ${details.map((d, i) => (open[i] ? this.renderDetailBox(sec, d, i, s) : nothing))}
      </div>
    </div>`;
  }

  /** Who ran a session, as one fact: its label, unless the value says what it is (`bare`), then its value. */
  private fact(t: TranscriptTag) {
    // a space between the label and the value: a screen reader reads them apart
    return html`<span class="fact ${t.look ?? ''}" part="tag" title=${t.tip ?? nothing}><span class=${t.bare ? 'sr' : 'fact-l'}>${t.label}</span> <span
        class="fact-v">${t.value}</span></span>`;
  }

  private toggleDetail(key: string): void {
    if (this.openDetails.has(key)) this.openDetails.delete(key);
    else this.openDetails.add(key);
    this.requestUpdate();
  }

  /** An open detail: code as it is, prose as `renderDetail` draws it; with a copy button when it names one. */
  private renderDetailBox(sec: TranscriptSection, d: TranscriptDetail, i: number, s: TranscriptStrings) {
    const host = { s, copied: this.copied, copy: (key: string, text: string) => this.copy(key, text) };
    return html`<div class="dbox ${d.code ? 'code' : 'text'}" id=${`detail-${i}`}>
      ${d.copy ? copyButton(host, `${sec.id}:${d.id}`, d.copy, d.text) : nothing}
      ${
        d.code
          ? html`<pre class="inv-cmd"><code>${d.text}</code></pre>`
          : html`<div class="inv-ptext">${this.renderDetail ? this.renderDetail(d) : html`<div class="md-doc tx">${this.md(`${sec.id}:${d.id}`, d.text)}</div>`}</div>`
      }
    </div>`;
  }

  private md(id: string, raw: string) {
    if (!this.markdown) return raw;
    const hit = this.mdCache.get(id);
    if (hit?.raw === raw) return unsafeHTML(hit.html);
    const out = this.markdown(raw);
    this.mdCache.set(id, { raw, html: out });
    return unsafeHTML(out);
  }

  /** A run of calls that only read: one line with how many reads and searches; open (or all open), the calls. */
  private renderGroup(g: CallGroup, all: boolean, s: TranscriptStrings, cards: CardHost): TemplateResult {
    const calls = g.cards.map((c) => toolCard(cards, c));
    if (all) return html`${calls}`;
    const open = this.isOpen(g.id);
    const fresh = g.cards.some((c) => this.fresh(c.id));
    const tip = g.cards.map((c) => `${c.name} ${c.full ?? c.summary}`).join('\n');
    return html`<div class="row group${fresh ? ' fresh' : ''}" data-group=${g.id}>
        <span class="gut" aria-hidden="true"><i class="mk"></i></span>
        <button type="button" class="gh" aria-expanded=${open ? 'true' : 'false'} title=${tip} @click=${() => this.toggleOpen(g.id)}>
          ${chevron}${g.reads ? html`<span class="f num">${s.reads(g.reads)}</span> ` : nothing}${
            g.searches ? html`<span class="f num">${s.searches(g.searches)}</span>` : nothing
          }
        </button>
      </div>
      ${open ? calls : nothing}`;
  }

  /** A row on the line: its mark, then what it shows. */
  private row(
    cls: string,
    part: string,
    id: string,
    body: TemplateResult,
    title?: string,
    mark: TemplateResult | typeof nothing = nothing,
  ) {
    return html`<div class="row ${cls}${this.fresh(id) ? ' fresh' : ''}" part=${part} title=${title ?? nothing}>
      <span class="gut" aria-hidden="true"><i class="mk">${mark}</i></span>${body}
    </div>`;
  }

  private renderItem(it: TranscriptItem, s: TranscriptStrings, cards: CardHost) {
    switch (it.type) {
      case 'prompt':
        return this.row(
          'msg prompt',
          'bubble',
          it.id,
          html`<div class="bd"><span class="hd">${s.prompt}</span><span class="meta num">${s.characters(it.text.length)}</span></div>`,
          it.text.slice(0, 600),
        );
      case 'message':
        // The agent's own words carry no head: their mark names them for a screen reader.
        return html`<div class="row msg say${this.fresh(it.id) ? ' fresh' : ''}" part="bubble">
          <span class="gut"><i class="mk" role="img" aria-label=${s.assistant} title=${s.assistant}></i></span>
          <div class="bd tx">${this.md(it.id, it.text)}</div>
        </div>`;
      case 'reasoning':
        return this.row(
          'msg think',
          'bubble',
          it.id,
          html`<div class="bd"><div class="hd">${s.reasoning}</div><div class="tx">${this.md(it.id, it.text)}</div></div>`,
        );
      case 'event':
        return this.row(
          'msg event',
          'bubble',
          it.id,
          html`<div class="bd"><span class="hd">${it.title}</span>${it.text ? html`<span class="meta">${it.text}</span>` : nothing}</div>`,
          undefined,
          eventMark(it.icon),
        );
      case 'line':
        return this.row('sysline', 'line', it.id, html`<span class="tx">${it.text}</span>`);
      case 'tool':
        return toolCard(cards, it);
    }
  }

  /**
   * The live end: what runs now and for how long. A tool call that runs and is the last
   * item is the live end itself; one that runs above later items is named here; with none,
   * the session waits for its model. A time shows once the reader saw it start.
   */
  private liveRow(sec: TranscriptSection | null, s: TranscriptStrings) {
    const items = sec?.items ?? [];
    const last = items[items.length - 1];
    if (last?.type === 'tool' && last.status === 'running') return nothing;
    const running = items.findLast((it): it is ToolCard => it.type === 'tool' && it.status === 'running');
    const since = running ? (this.arrivals.get(running.id) ?? 0) : this.lastArrival;
    return html`<div class="row live">
      <span class="gut" aria-hidden="true"><i class="mk"></i></span>
      <div class="bd">
        ${
          running
            ? html`<span class="sr">${s.running}</span> <span class="ln">${running.name || s.tool}</span>
                <span class="ls" title=${running.full ?? running.summary}>${running.summary}</span>`
            : sec
              ? html`<span>${s.waiting}</span>`
              : html`<span>${s.running}</span>`
        }
        ${since ? html`<span class="num el"><cae-elapsed .since=${since}></cae-elapsed></span>` : nothing}
      </div>
    </div>`;
  }
}

declare global {
  interface HTMLElementTagNameMap {
    'cae-transcript': CaeTranscript;
  }
}
