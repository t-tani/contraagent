// Text: code, captions, words read only by screen readers, line breaks in a
// tight box, links.
import { css } from 'lit';

export const textStyles = css`
  .jmono, code, .mono { font-family: var(--mono); }
  /* read by screen readers, not shown: the word beside a status mark or an icon */
  .sr { position: absolute; width: 1px; height: 1px; padding: 0; margin: -1px; overflow: hidden; clip: rect(0 0 0 0); white-space: nowrap; border: 0; }
  .jmono { font-size: var(--font-size-xs); }
  .meta { color: var(--text-muted); font-size: var(--font-size-xs); }
  /* a label in a tight box: it wraps at spaces and between phrases, never inside a word (Japanese included) */
  .words { word-break: keep-all; overflow-wrap: break-word; line-break: strict; }
  /* one fact of a row in .words (factLine): the line breaks between facts first, inside one only when it is wider than the box */
  .words .f { display: inline-block; max-width: 100%; }
  .words .f + .f { margin-inline-start: 0.6em; }
  @supports (word-break: auto-phrase) {
    .words:lang(ja) { word-break: auto-phrase; }
  }
  /* a figure that changes in place (a count, a time, a cost, a clock): every digit as wide as the others, so it does not shift as it changes */
  .num { font-variant-numeric: tabular-nums; }
  .mut, .jdim { color: var(--text-muted); }
  /* a word that needs no look beside those that do (a task done among failures): quieter than the text, readable on any row */
  .quiet { color: var(--text-2); }
  a.lnk { color: var(--accent); cursor: pointer; text-decoration: none; }
  a.lnk:hover { text-decoration: underline; }
`;
