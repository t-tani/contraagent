// A status mark: a small square cell in a state's look (`data-tone` for its colour,
// `data-shape` for its form), sized by `--m`. In a `.big` group a badge (`data-n`)
// is written in the cell.
import { css } from 'lit';

/*
 * Each shape keeps a form of its own, so a state never rests on its colour alone: a full
 * cell (round), a cell crossed out (square), a hollow cell (ring), a cell filled to half
 * (half), a hatched cell (hatched). A running cell has a ring around it, which pulses.
 */
export const markStyles = css`
  .mark { width: var(--m); height: var(--m); padding: 0; margin: 0; border: 0; border-radius: 2px; background: var(--tone, var(--status-done)); opacity: 0.92;
    cursor: pointer; position: relative; flex: none; transition: opacity 0.2s, background-color 0.3s; }
  .mark:not([data-tone]) { --tone: initial; }
  .mark[data-tone='muted'] { opacity: 0.55; }
  /* Running: a ring a pixel off the cell, fading in and out slowly; it stays still for a reader who asks for less motion. */
  .mark[data-tone='running'] { opacity: 1; outline: 1.5px solid var(--status-running); outline-offset: 1px; animation: cell-pulse 2.4s ease-in-out infinite; }
  @keyframes cell-pulse { 50% { outline-color: color-mix(in srgb, var(--status-running) 25%, transparent); } }
  .mark[data-shape='ring'] { background: transparent; box-shadow: inset 0 0 0 1.5px var(--tone, var(--text-muted)); }
  .mark[data-shape='hatched'] { background: repeating-linear-gradient(135deg, transparent 0 2px, color-mix(in srgb, var(--tone) 55%, transparent) 2px 3px);
    box-shadow: inset 0 0 0 1.5px var(--tone); opacity: 1; }
  .mark[data-shape='half'] { background: linear-gradient(0deg, var(--tone) 50%, transparent 50%); box-shadow: inset 0 0 0 1.5px var(--tone); opacity: 1; }
  /* A problem: the cell crossed out, in the page's colour. */
  .mark[data-shape='square'] { opacity: 1; --cut: var(--bg);
    background:
      linear-gradient(45deg, transparent 44%, var(--cut) 44% 56%, transparent 56%),
      linear-gradient(-45deg, transparent 44%, var(--cut) 44% 56%, transparent 56%),
      var(--tone, var(--status-failed)); }
  /* A badge (a count): written in a big cell; a small cell has a hole instead. */
  .mark[data-n]::after { content: ''; position: absolute; inset: 32%; border-radius: 1px; background: var(--card); }
  .big .mark[data-n]::after { content: attr(data-n); inset: 0; display: grid; place-items: center; border-radius: 0; background: none;
    font: 700 max(7px, calc(var(--m) - 3px)) / 1 var(--sans); color: var(--bg); letter-spacing: -0.5px; }
  .big .mark:is(:not([data-tone]), [data-tone='attention'], [data-tone='muted'], [data-shape='ring'])[data-n]::after { color: var(--text); }
  .mark:hover, .mark:focus-visible { outline: var(--focus-width) solid var(--text); outline-offset: 1px; z-index: 2; }
  .mark.sel { outline: var(--focus-width) solid var(--accent); outline-offset: 2px; z-index: 2; }
  /* Forced colours take fills, shadows and gradients away: each form is drawn again in the text's system colour, so a
     mark still shows and still tells its state by its form (full, crossed out, hollow, half, hatched, ringed). */
  @media (forced-colors: active) {
    .mark, .mark:is([data-tone], [data-shape]) { forced-color-adjust: none; opacity: 1; background: CanvasText; box-shadow: none; }
    .mark[data-shape='square'] { --cut: Canvas; background:
      linear-gradient(45deg, transparent 40%, Canvas 40% 60%, transparent 60%),
      linear-gradient(-45deg, transparent 40%, Canvas 40% 60%, transparent 60%),
      CanvasText; }
    .mark[data-shape='ring'], .mark[data-shape='hatched'] { background: Canvas; border: 1.5px solid CanvasText; }
    .mark[data-shape='hatched'] { border-style: dashed; }
    .mark[data-shape='half'] { background: Canvas; border: 1.5px solid CanvasText; border-block-end-width: calc(var(--m) / 2); }
    .mark[data-tone='running'] { outline: 1.5px solid CanvasText; }
    @keyframes cell-pulse { 50% { outline-color: Canvas; } }
    .big .mark[data-n]::after { color: Canvas; }
    .big .mark:is([data-shape='ring'], [data-shape='hatched'], [data-shape='half'])[data-n]::after { color: CanvasText; }
    .mark[data-n]::after { background: Canvas; }
    .mark:hover, .mark:focus-visible { outline-color: CanvasText; }
    .mark.sel { outline-color: Highlight; }
  }
  @media (prefers-reduced-motion: reduce) {
    .mark { transition: none; }
    .mark[data-tone='running'] { animation: none; }
  }
`;
