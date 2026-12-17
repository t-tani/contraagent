// A tool call as a card: its name, summary and status on one line; open, its
// command and output (long ones folded), or a web search's query and the pages
// it returned, or a page's URL.
import { html, nothing, type TemplateResult } from 'lit';
import type { ToolCard, TranscriptStrings } from './types.js';

/** Tool output longer than this is folded. */
const FOLD_AT = 1200;
/** A tool card shows at most this much of a command or an output. */
const SHOW_MAX = 4000;

/** What a card needs of the element that draws it. */
export interface CardHost {
  s: TranscriptStrings;
  live: boolean;
  /** The card scrolled to by `reveal`. */
  revealed: string;
  isOpen(id: string): boolean;
  toggle(id: string): void;
  /** The folded code blocks that are unfolded. */
  folds: Set<string>;
  requestUpdate(): void;
}

/** The host of a URL, for the line under a result; '' when it does not parse. */
function hostOf(url: string): string {
  try {
    return new URL(url).host;
  } catch {
    return '';
  }
}

function codeBlock(h: CardHost, text: string, id: string): TemplateResult {
  const pre = html`<pre><code>${text.slice(0, SHOW_MAX)}</code></pre>`;
  if (text.length <= FOLD_AT) return pre;
  const open = h.folds.has(id);
  return html`<div>
    <div class="fold ${open ? 'open' : ''}">${pre}</div>
    <button type="button" class="foldbtn" @click=${() => {
      if (open) h.folds.delete(id);
      else h.folds.add(id);
      h.requestUpdate();
    }}>${open ? h.s.showLess : h.s.showAll(text.length)}</button>
  </div>`;
}

/** The open card's body: a web search's query and its links, or a page's URL, or the command; then the output. */
function cardBody(h: CardHost, c: ToolCard) {
  const subject = c.query || c.page;
  if (!subject) return commandBody(h, c);
  const links = c.links ?? [];
  const url = !c.query && /^https?:\/\//.test(subject);
  return html`<div class="wq">
      <span class="wl">${c.query ? h.s.query : h.s.page}</span>${
        url ? html`<a class="plink" href=${subject} target="_blank" rel="noopener noreferrer">${subject}</a>` : html`<b>${subject}</b>`
      }
    </div>
    ${
      links.length
        ? html`<ol class="links">
          ${links.map(
            (r) =>
              html`<li><a href=${r.url} target="_blank" rel="noopener noreferrer">${r.title}</a><span class="host">${hostOf(r.url)}</span></li>`,
          )}
        </ol>`
        : nothing
    }
    ${webOutput(h, c, links.length > 0)}`;
}

/** A command's body: the command, then its output once there is one. */
function commandBody(h: CardHost, c: ToolCard) {
  const out = c.output;
  if (out === null) return codeBlock(h, c.body ?? '', `${c.id}:cmd`);
  return html`${c.body ? codeBlock(h, c.body, `${c.id}:cmd`) : nothing}${codeBlock(h, out, `${c.id}:out`)}`;
}

/** A web call's output, its full text: folded under the pages when it returned any. */
function webOutput(h: CardHost, c: ToolCard, folded: boolean) {
  if (c.output === null) return nothing;
  const block = codeBlock(h, c.output, `${c.id}:out`);
  return folded ? html`<details class="rawfold"><summary>${h.s.fullText}</summary>${block}</details>` : block;
}

/**
 * A call's one line. A path gives up its directories when the line is short and
 * keeps its file name, which is what tells one call from the next; any other
 * text is cut at its end. The text is one string either way: a selection copies it whole.
 */
function summaryLine(summary: string, full = summary): TemplateResult {
  const cut = summary.lastIndexOf('/');
  const path = cut > 0 && cut < summary.length - 1 && !/\s/.test(summary);
  return path
    ? html`<span class="tp path" title=${full}><span class="tp-a">${summary.slice(0, cut)}</span><span class="tp-z">${summary.slice(cut)}</span></span>`
    : html`<span class="tp" title=${full === summary ? nothing : full}>${summary}</span>`;
}

/**
 * A call's status in words, after its mark, for a call that did not simply finish: one that failed,
 * one running while the transcript is live, else one interrupted. A call that finished says so to a
 * screen reader only: most calls finish, and the marks are for those that did not.
 */
function statusOf(h: CardHost, c: ToolCard): TemplateResult {
  const { s } = h;
  if (c.status === 'ok') return html`<span class="sr">${s.done}</span>`;
  if (c.status === 'error') return html`<span class="st-err"><span aria-hidden="true">✕</span> ${s.failed}</span>`;
  if (h.live) return html`<span class="st-run"><i class="pdot"></i>${s.running}</span>`;
  return html`<span class="st-int" title=${s.interruptedTip}><span aria-hidden="true">◌</span> ${s.interrupted}</span>`;
}

/** A card's class, by its call's status. */
const STATUS_CLASS: Record<ToolCard['status'], string> = { running: 'run', error: 'err', ok: 'ok' };

/** What a card shows, as its `data-tool`: a web search, a page read, else its icon's key. */
function toolKind(c: ToolCard): string {
  if (c.query) return 'web-search';
  if (c.page) return 'web-fetch';
  return c.icon;
}

export function toolCard(h: CardHost, c: ToolCard): TemplateResult {
  const { s } = h;
  const open = h.isOpen(c.id);
  const n = c.links?.length ?? 0;
  return html`<div class="toolcard ${STATUS_CLASS[c.status]} ${h.revealed === c.id ? 'revealed' : ''}" part="tool" data-tool=${toolKind(c)} data-card=${c.id}>
    <div class="th" role="button" tabindex="0" aria-expanded=${open ? 'true' : 'false'} @click=${() => h.toggle(c.id)} @keydown=${(
      e: KeyboardEvent,
    ) => {
      if (e.key !== 'Enter' && e.key !== ' ') return;
      e.preventDefault();
      (e.currentTarget as HTMLElement).click();
    }}>
      <span class="tn">${c.name || s.tool}</span>${summaryLine(c.summary, c.full)}<span class="ti ${n ? '' : 'intent'}"
        >${n ? s.results(n) : c.intent}</span
      >${statusOf(h, c)}
    </div>
    ${open ? html`<div class="tb" part="tool-body">${cardBody(h, c)}</div>` : nothing}
  </div>`;
}
