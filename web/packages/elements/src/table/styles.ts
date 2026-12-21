// The look of `<cae-data-table>`. A row is a grid of the columns' tracks
// (`--cae-data-table-columns`, set from the columns' widths), so every row
// lines up with the header without a table layout pass. Rows wider than the
// host scroll sideways inside the table; the host is a container, so the
// host's `cellStyles` can drop or narrow columns by its width (`@container`).
import { css } from 'lit';

export const dataTableStyles = css`
  :host { display: block; container-type: inline-size; }
  table { display: block; width: 100%; border-collapse: collapse; overflow-x: auto; }
  caption { display: block; text-align: start; }
  thead, tbody { display: block; }
  tr { display: grid; grid-template-columns: var(--cae-data-table-columns); column-gap: var(--cae-data-table-gap, 12px);
    align-items: center; padding: var(--cae-data-table-row-padding, 6px 12px); }
  th, td { display: block; min-width: 0; padding: 0; text-align: start; font-weight: inherit; }
  /* a column of figures (its cells at the end): the face of figures, every digit as wide as the others */
  [data-align='end'] { text-align: end; font-family: var(--mono); font-variant-numeric: tabular-nums; }
  /* the column names: small, in the face of figures, spaced */
  thead tr { color: var(--text-muted); font-family: var(--mono); font-size: calc(var(--font-size-xs) * 11 / 12); letter-spacing: 0.03em;
    border-bottom: 1px solid var(--line); }
  tbody tr { border-bottom: 1px solid var(--line-faint); }
  tbody tr[data-key] { cursor: pointer; }
  table.passive tbody tr[data-key] { cursor: default; }
  tbody tr[data-key]:hover { background: var(--raise); }
  tbody tr[data-key]:focus-visible { outline-offset: -2px; }
  tbody tr[aria-current='true'] { background: var(--accent-bg); }
  tbody tr[data-tone='running'] { background: var(--status-running-bg); }
  tbody tr[data-tone='failed'] { background: color-mix(in srgb, var(--status-failed) 6%, transparent); box-shadow: inset 3px 0 0 var(--status-failed); }
  @media (forced-colors: active) {
    tbody tr[aria-current='true'] { outline: 2px solid Highlight; outline-offset: -2px; }
    tbody tr[data-tone='failed'] { border-inline-start: 3px solid CanvasText; }
  }
  tr.spacer { display: block; padding: 0; border: 0; }
  tr.empty { display: block; border: 0; padding: 0; }
  tr.empty td { color: var(--text-muted); padding: 8px; }
  .sort { display: inline-flex; align-items: center; gap: 4px; padding: 0; border: 0; background: none; color: inherit; font: inherit; cursor: pointer; }
  .sort:hover { color: var(--text); }
  .arrow { font-size: 0.85em; }
`;
