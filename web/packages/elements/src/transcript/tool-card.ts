// A tool call as a row on the transcript's line of time: a small square on the
// line, then the tool's icon, its name, summary and status; open, its command and
// output (long ones folded, each with a copy button), or a web search's query and
// the pages it returned, or a page's URL. A call that runs or failed has its square
// and a line along its start in its status colour.
import { html, nothing, type TemplateResult } from 'lit';
import { copyButton, type CopyHost } from './copy.js';
import { toolIcon } from './marks.js';
import type { ToolCard } from './types.js';

/** Tool output longer than this is folded. */
const FOLD_AT = 1200;
/** A tool card shows at most this much of a command or an output. */
const SHOW_MAX = 4000;

/** What a card needs of the element that draws it. */
export interface CardHost extends CopyHost {
  live: boolean;
  /** The card scrolled to by `reveal`. */
  revealed: string;
  isOpen(id: string): boolean;
  toggle(id: string): void;
  /** The folded code blocks that are unfolded. */
  folds: Set<string>;
  /** When the item `id` arrived while the reader watched (epoch ms); 0 when it was there from the start. */
  arrived(id: string): number;
  /** The item `id` arrived a moment ago: it takes a short tint. */
  fresh(id: string): boolean;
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

/** A command or an output: its first part, folded when long, with a button that copies all of it. */
function codeBlock(h: CardHost, text: string, id: string, copy: string): TemplateResult {
  const pre = html`<pre><code>${text.slice(0, SHOW_MAX)}</code></pre>`;
  const button = text ? copyButton(h, id, copy, text) : nothing;
  if (text.length <= FOLD_AT) return html`<div class="blk">${button}${pre}</div>`;
  const open = h.folds.has(id);
  return html`<div class="blk">
    ${button}<div class="fold ${open ? 'open' : ''}">${pre}</div>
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
  const cmd = c.body ? codeBlock(h, c.body, `${c.id}:cmd`, h.s.copyCommand) : nothing;
  return out === null ? cmd : html`${cmd}${codeBlock(h, out, `${c.id}:out`, h.s.copyOutput)}`;
}

/** A web call's output, its full text: folded under the pages when it returned any. */
function webOutput(h: CardHost, c: ToolCard, folded: boolean) {
  if (c.output === null) return nothing;
  const block = codeBlock(h, c.output, `${c.id}:out`, h.s.copyOutput);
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
 * A call's status in words, for a call that did not simply finish: one that failed, one
 * running while the transcript is live (with the time since it started, when the reader
 * saw it start), else one interrupted. A call that finished says nothing: most calls
 * finish, and the marks are for those that did not.
 */
function statusOf(h: CardHost, c: ToolCard): TemplateResult | typeof nothing {
  const { s } = h;
  if (c.status === 'ok') return nothing;
  if (c.status === 'error') return html`<span class="st-err"><span aria-hidden="true">✕</span> ${s.failed}</span>`;
  if (h.live) {
    const since = h.arrived(c.id);
    return html`<span class="st-run">${s.running}${
      since ? html`<span class="num"><cae-elapsed .since=${since}></cae-elapsed></span>` : nothing
    }</span>`;
  }
  return html`<span class="st-int" title=${s.interruptedTip}><span aria-hidden="true">◌</span> ${s.interrupted}</span>`;
}

/** A card's class, by its call's status: a call still running in a transcript no longer live was interrupted (`int`). */
const statusClass = (h: CardHost, c: ToolCard): string => {
  if (c.status === 'running') return h.live ? 'run' : 'int';
  return c.status === 'error' ? 'err' : 'ok';
};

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
  const cls = `row toolcard ${statusClass(h, c)}${h.revealed === c.id ? ' revealed' : ''}${h.fresh(c.id) ? ' fresh' : ''}`;
  const kind = toolKind(c);
  return html`<div class=${cls} part="tool" data-tool=${kind} data-card=${c.id}>
    <span class="gut" aria-hidden="true"><i class="mk"></i></span>
    <div class="card">
      <div class="th" role="button" tabindex="0" aria-expanded=${open ? 'true' : 'false'} @click=${() => h.toggle(c.id)} @keydown=${(
        e: KeyboardEvent,
      ) => {
        if (e.key !== 'Enter' && e.key !== ' ') return;
        e.preventDefault();
        (e.currentTarget as HTMLElement).click();
      }}>
        <span class="tn">${toolIcon(kind)}${c.name || s.tool}</span>${summaryLine(c.summary, c.full)}<span class="ti ${n ? '' : 'intent'}"
          >${n ? s.results(n) : c.intent}</span
        >${statusOf(h, c)}
      </div>
      ${open ? html`<div class="tb" part="tool-body">${cardBody(h, c)}</div>` : nothing}
    </div>
  </div>`;
}
