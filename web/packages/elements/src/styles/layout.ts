// Layout: the 12-column grid, a panel, a panel of parts that share their
// lines, a section heading, an empty state, a short clickable row. The grid is
// a container: its columns follow its own width, not the window's.
import { css } from 'lit';

export const layoutStyles = css`
  .g12 { display: grid; grid-template-columns: repeat(12, minmax(0, 1fr)); gap: 16px; container-type: inline-size; }
  .c12 { grid-column: span 12; }
  .c7 { grid-column: span 7; }
  .c5 { grid-column: span 5; }
  @container (max-width: 1100px) {
    .c7, .c5 { grid-column: span 12; }
  }
  .panel { background: var(--panel); border: 1px solid var(--line); border-radius: var(--radius-lg); padding: 12px 16px; min-width: 0; }
  :is(.panel, .hairline-grid > *) > h3 { margin: 0 0 8px; display: flex; align-items: center; gap: 8px; font-size: var(--font-size-sm); font-weight: 600; line-height: 1.4; color: var(--text); text-wrap: balance; }
  :is(.panel, .hairline-grid > *) > h3 .r { margin-inline-start: auto; font-weight: 400; font-size: var(--font-size-xs); color: var(--text-muted); }
  /* A panel of parts (its children, in the columns a page gives it) that share their lines: each part's outline
     falls in the 1px between two parts, the panel's own line and corners clip the outlines at its edge, and an
     outline keeps its line in forced colours. */
  .hairline-grid { display: grid; gap: 1px; background: var(--panel); border: 1px solid var(--line); border-radius: var(--radius-lg);
    overflow: clip; min-width: 0; }
  .hairline-grid > * { outline: 1px solid var(--line); padding: 12px 16px; min-width: 0; }
  .sect-h { margin: 16px 0 8px; font-size: var(--font-size-sm); color: var(--text); font-weight: 600; }
  .sect-h .meta { margin-left: 8px; font-weight: 400; }

  /* a state with nothing to report: one line, where the content would start */
  .blank { display: flex; flex-wrap: wrap; align-items: baseline; gap: 4px 8px; padding: 10px 2px; color: var(--text-muted); }
  .blank b { font-weight: 400; }
  .blank b { color: var(--text-2); font-weight: 600; }
  .blank a.lnk { text-decoration: underline; }
  .blank.small { padding: 24px; }

  /* a short clickable row (failures, launches): a button, or a row whose name (.fl-name) is the button */
  .fl { padding: 7px 10px; border-radius: var(--radius-md); cursor: pointer; display: grid; grid-template-columns: auto 1fr auto; gap: 2px 10px; align-items: baseline; }
  button.fl { width: 100%; background: none; border: 0; color: inherit; text-align: start; }
  .fl-name { background: none; border: 0; padding: 0; color: inherit; font-weight: 700; text-align: start; cursor: pointer; min-width: 0; }
  .fl > .meta:last-child { grid-column: 1 / 4; overflow: hidden; text-overflow: ellipsis; }
  .fl:hover { background: var(--raise); }
`;
