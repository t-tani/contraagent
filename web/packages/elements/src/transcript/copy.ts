// A button that copies a text (a command, an output, a prompt): an icon with
// its name, which says "Copied" for a moment after a press.
import { html, nothing, svg, type TemplateResult } from 'lit';
import type { TranscriptStrings } from './types.js';

/** The last copy: which button, and whether the browser copied the text. */
export interface Copied {
  key: string;
  ok: boolean;
}

/** What a copy button needs of the element that draws it. */
export interface CopyHost {
  s: TranscriptStrings;
  /** The last copy, while it is shown; null after. */
  copied: Copied | null;
  copy(key: string, text: string): void;
}

/** Two sheets, one over the other. */
const copyIcon = html`<svg class="ic" width="14" height="14" viewBox="0 0 16 16" aria-hidden="true" focusable="false">
  ${svg`<rect x="5.5" y="5.5" width="8.5" height="8.5" rx="1.6" fill="none" stroke="currentColor" stroke-width="1.3"></rect>
  <path d="M10.5,3.2 V3.1 A1.6,1.6 0 0 0 8.9,1.5 H3.1 A1.6,1.6 0 0 0 1.5,3.1 V8.9 A1.6,1.6 0 0 0 3.1,10.5 H3.2" fill="none" stroke="currentColor" stroke-width="1.3" stroke-linecap="round"></path>`}
</svg>`;

/** The button that copies `text`, named `name`; `key` tells it from the others. */
export function copyButton(h: CopyHost, key: string, name: string, text: string): TemplateResult {
  const said = h.copied?.key === key ? (h.copied.ok ? h.s.copied : h.s.notCopied) : '';
  return html`<button type="button" class="cp ${said ? 'said' : ''}" aria-label=${said ? nothing : name} title=${name}
    @click=${(e: Event) => {
      e.stopPropagation();
      h.copy(key, text);
    }}>${said || copyIcon}</button>`;
}
