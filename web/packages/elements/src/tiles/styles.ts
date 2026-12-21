// The look of `<cae-stat-tiles>`: figures in rows, a line between two of a
// row, a value's lines beside it while they fit, neutral by default; or, compact,
// the figures in lines of text. A tile with a tone takes it on its value and on the
// mark before its label. The host is a container: fewer columns, and smaller
// values, as it narrows.
import { css } from 'lit';

export const statTilesStyles = css`
  /* The line before a tile stands in the middle of the space before it, whatever a page gives the tile itself
     (its part); the one before the first tile of a row lies outside the host, which clips it. */
  :host { display: block; container-type: inline-size; overflow-x: clip; }
  .tiles { --_gap: var(--cae-stat-tiles-gap, 32px); display: grid; grid-template-columns: repeat(var(--cae-stat-tiles-columns, 5), minmax(0, 1fr));
    gap: min(var(--_gap), 12px) var(--_gap); }
  @container (max-width: 1100px) { .tiles { grid-template-columns: repeat(4, minmax(0, 1fr)); } }
  @container (max-width: 660px) { .tiles { grid-template-columns: repeat(2, minmax(0, 1fr)); } }
  @container (max-width: 420px) { .value { font-size: var(--font-size-xl); } }
  @container (max-width: 240px) { .tiles { grid-template-columns: minmax(0, 1fr); } }
  .tile { position: relative; min-width: 0; }
  .tile::before { content: ''; position: absolute; inset-block: 0; inset-inline-start: calc(var(--_gap) / -2); border-inline-start: 1px solid var(--line); }
  /* a label and its value in the face of figures, the value's digits as wide as each other */
  .label { font-family: var(--mono); font-size: calc(var(--font-size-xs) * 11 / 12); letter-spacing: 0.03em; color: var(--text-muted); }
  /* The value, and its lines beside it while they have room there (under it otherwise): no empty space under a value. */
  .body { display: flex; flex-wrap: wrap; align-items: center; column-gap: 12px; }
  .value { overflow-wrap: anywhere; font-family: var(--mono); font-size: var(--font-size-2xl); font-weight: 600; line-height: 1.15; font-variant-numeric: tabular-nums;
    color: var(--text); }
  .subs { flex: 1 1 10em; min-width: 0; }
  .sub { font-size: var(--font-size-xs); color: var(--text-muted); line-height: 1.4; }
  /* a tile with an action is a link as a whole: the link covers the tile */
  .action { position: absolute; inset: 0; border-radius: var(--radius-md); }
  .action:focus-visible { outline-offset: 2px; }
  .tile:has(.action):hover .label { color: var(--accent); }
  .tile[data-tone] .value, .tile[data-tone] .label::before { color: var(--tone); }
  .label[data-mark]::before { display: inline-block; }
  /* compact: the tiles in lines of text, a tile's label, value and lines in one run that breaks between its parts,
     the line between two tiles of a line kept */
  :host([compact]) .tiles { --_gap: var(--cae-stat-tiles-gap, 24px); display: flex; flex-wrap: wrap; align-items: baseline; gap: 4px var(--_gap); }
  :host([compact]) :is(.tile, .body, .subs) { display: flex; flex-wrap: wrap; align-items: baseline; column-gap: 6px; }
  :host([compact]) .subs { flex: 0 1 auto; }
  :host([compact]) .value { font-size: var(--font-size-sm); line-height: 1.5; }
  :host([compact]) .sub:empty { display: none; }
  :host([compact]) .sub:not(:empty) ~ .sub::before { content: '|'; content: '|' / ''; margin-inline-end: 6px; color: var(--text-muted); }
`;
