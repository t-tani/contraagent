// The styles of `ca-monitor`: its header and the view below. The tab list's
// (and the filter at its end) are in `tabs.ts`. The monitor is a container
// (`ca-monitor`): its parts follow the width it is given, not the window's, so
// it fits any box of a page that embeds it.
import { css } from 'lit';

export const monitorStyles = css`
  :host { display: flex; flex-direction: column; height: 100%; min-height: 0; font: var(--font-size-sm) / 1.5 var(--sans); color: var(--text);
    background: var(--backdrop); container: ca-monitor / inline-size; }
  /* One line: the name, the pages, the run; then the tasks that run or wait for an answer, the search, the connection and the settings at the end. */
  header { flex: none; display: flex; gap: 12px; align-items: center; padding: 6px 16px; min-height: 48px; position: relative; z-index: 20; }
  /* a page of no run (the trends, the hosts) has no tab list under the header: the line under it is the header's */
  header.solo { border-bottom: 1px solid var(--line); }
  .brand { display: flex; align-items: center; gap: 8px; font-weight: 650; font-size: var(--font-size-md); letter-spacing: -0.01em; }
  /* the name stays on one line and whole up to a third of the width; the run button gives up its width instead */
  .brand { flex: none; max-width: 30cqi; white-space: nowrap; }
  .brand span { overflow: hidden; text-overflow: ellipsis; }
  .brand svg { width: 20px; height: 20px; flex: none; }
  .logo-braces { stroke: var(--text); }
  /* the spark is the brand's, as the favicon and the logo draw it, whatever the theme */
  .spark-a { stop-color: #5b7cfa; }
  .spark-b { stop-color: #a66bf6; }
  .logo-spark { transform-origin: 60px 60px; }
  /* a live run: the spark beats (it stays still for a reader who asks for less motion) */
  :host([live]) .logo-spark { animation: core-beat 1.8s var(--ease) infinite; }
  @keyframes core-beat { 0%, 100% { transform: scale(1); } 50% { transform: scale(0.72); } }
  /* an svg keeps its own colours in forced colours: the mark takes the text's */
  @media (forced-colors: active) {
    .logo-braces { stroke: CanvasText; }
    .spark-a, .spark-b { stop-color: CanvasText; }
  }
  /* The run: its state, its name and its line of facts, in a field that opens the list of runs. */
  /* The pages: a row of buttons in one field, the page shown raised. */
  .pages { flex: none; display: flex; gap: 2px; padding: 2px; border-radius: var(--radius-md); background: var(--well); }
  .pages button { height: 26px; padding: 0 10px; border: 0; border-radius: calc(var(--radius-md) - 2px); background: none; color: var(--text-2); font: inherit;
    font-size: var(--font-size-xs); font-weight: 500; cursor: pointer; white-space: nowrap; }
  .pages button:hover { color: var(--text); }
  .pages button[aria-current='page'] { background: var(--panel); color: var(--text); box-shadow: inset 0 0 0 1px var(--line2); }
  .pages .ic { color: var(--tone); font-weight: 700; margin-inline-end: 4px; }
  @media (forced-colors: active) {
    .pages button[aria-current='page'] { outline: 1px solid Highlight; }
  }
  .runbtn { display: flex; align-items: center; gap: 8px; min-width: min(150px, 100%); max-width: 56cqi; height: 30px; cursor: pointer; padding: 0 10px;
    border-radius: var(--radius-md); background: var(--card); border: 1px solid var(--line); color: var(--text);
    transition: border-color 0.15s, background 0.15s; }
  .runbtn:hover, .runbtn[aria-expanded='true'] { border-color: var(--line2); background: var(--raise); }
  /* a page of no run: the run the Runs page returns to, quieter */
  .runbtn.away { background: none; color: var(--text-2); }
  .runbtn.away .rn { font-weight: 500; }
  .rn { font-weight: 600; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; flex: 0 1 auto; min-width: 0; max-width: 40%; }
  .rs { color: var(--text-muted); font-size: var(--font-size-xs); font-variant-numeric: tabular-nums; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .chev { flex: none; width: 12px; height: 12px; color: var(--text-muted); margin-inline-start: 2px; }
  /* a hub: the run's host, after its name */
  .hostchip { flex: none; font-family: var(--mono); font-size: var(--font-size-xs); color: var(--text-2); padding: 0 6px; background: var(--raise);
    border-radius: var(--radius-sm); white-space: nowrap; max-width: 24ch; overflow: hidden; text-overflow: ellipsis; }
  .runbtn .pill { flex: none; }
  ca-run-picker { inset-inline-start: 16px; }
  /* the controls keep their width; the name and the run button give theirs */
  .hdr-right { margin-inline-start: auto; display: flex; align-items: center; gap: 12px; flex: none; white-space: nowrap; }
  /* The tasks that wait for an answer and run now: a count each, in its status, that steps through them. */
  .lpills { display: inline-flex; gap: 6px; }
  .lpill { display: inline-flex; align-items: center; gap: 6px; height: 24px; padding: 0 8px; border-radius: var(--radius-sm); font: inherit;
    font-size: var(--font-size-xs); font-weight: 600; color: var(--text); background: var(--tone-bg); border: 1px solid color-mix(in srgb, var(--tone) 45%, transparent);
    cursor: pointer; white-space: nowrap; }
  button.lpill:hover { border-color: var(--tone); }
  .lpill .ic { color: var(--tone); font-weight: 700; }
  .lpill.off { cursor: default; font-weight: 500; }
  .lpill[data-tone='attention'] .ic { animation: breathe-ring 1.6s ease-in-out infinite; }
  @keyframes breathe-ring { 0%, 100% { opacity: 0.55; } 50% { opacity: 1; } }
  /* The search: a field's look, its keys at its end. */
  .search { display: inline-flex; align-items: center; gap: 8px; height: 30px; min-width: 160px; padding: 0 6px 0 10px; border-radius: var(--radius-md);
    background: var(--well); border: 1px solid var(--well); color: var(--text-muted); font: inherit; font-size: var(--font-size-xs); cursor: pointer; }
  /* its line shows only under the pointer */
  .search:hover { border-color: var(--line2); color: var(--text-2); }
  .search svg { width: 14px; height: 14px; flex: none; }
  .search-l { flex: 1 1 auto; text-align: start; }
  .search kbd { font: inherit; font-size: 11px; padding: 0 5px; border: 1px solid var(--line2); border-radius: var(--radius-sm); color: var(--text-muted); }
  /* the connection to the monitor server: a dot, round while it holds; a hollow one when it is lost */
  .live-dot { width: 8px; height: 8px; border-radius: 50%; background: var(--status-running); display: inline-block; animation: breathe 1.8s ease-in-out infinite; }
  .live-dot.off { background: none; border: 1.5px solid var(--text-muted); animation: none; box-shadow: none; }
  @media (forced-colors: active) {
    .live-dot:not(.off) { forced-color-adjust: none; background: CanvasText; }
  }

  .api-error { flex: none; margin: 0; padding: 6px 16px; color: var(--status-failed); font: var(--font-size-xs) var(--mono); overflow-wrap: anywhere; }
  .api-error:empty { padding: 0; }
  /* --view-top: the room over the view, which a header that stays at the top of the view (a table's) covers; --view-x: the room
     between the view's edge and its text; --view-edge: the room between the view's edge and its parts */
  main { --view-top: 12px; --view-x: 16px; --view-edge: var(--view-x); --sticky-top: calc(-1 * var(--view-top)); flex: 1 1 auto; min-height: 0;
    overflow: auto; padding: var(--view-top) var(--view-edge) 32px; background: var(--bg); }
  /* a ledger (the overview, the tasks, the history): its strips and rows run from the view's one edge to the other, a line under
     each, and keep the room of --view-x inside */
  main.ledger { --view-top: 0px; --view-edge: 0px; }
  /* the tab's view (its panel): a box of no size of its own, its content laid out as the main part's */
  .view { display: contents; }
  /* the task view fills the view; a header taller than the room left for the transcript scrolls away above it (cqb: this box's height) */
  main.stream { display: flex; flex-direction: column; overflow: hidden auto; padding-bottom: 16px; container-type: size; }
  /* narrower: the search keeps its mark and keys; then only its mark */
  @container ca-monitor (max-width: 1100px) {
    .search { min-width: 0; }
    .search-l { display: none; }
  }
  /* too narrow for one line: the tasks that run or wait go under the name and the run button */
  @container ca-monitor (max-width: 900px) {
    header { flex-wrap: wrap; row-gap: 6px; }
    .lpills { order: 1; flex: 1 1 100%; }
    .hdr-right { display: contents; }
    .search { margin-inline-start: auto; }
    .search kbd { display: none; }
  }
  @container ca-monitor (max-width: 760px) {
    header { gap: 8px; padding: 4px 12px; }
    /* the run button takes the rest of the first line; its run line gives up its width first */
    /* it keeps room for a run's name: when the line has none left, the controls after it wrap to a line of their own */
    .runbtn { flex: 1 1 7rem; min-width: 7rem; max-width: none; overflow: hidden; }
    /* the run picker spans the header, 16px from each side */
    ca-run-picker { inset-inline: 16px; width: auto; }
    main { --view-x: 12px; }
    .api-error { padding-inline: 12px; }
  }
  /* a phone: the mark without the name; the run button keeps room for its run's name */
  @container ca-monitor (max-width: 480px) {
    header { gap: 6px; padding-inline: 10px; }
    .brand span { display: none; }
    .runbtn { padding: 0 8px; min-width: 6rem; }
    .pages button { padding: 0 8px; }
    /* the connection's dot: only its loss is shown */
    .hdr-right > [role='img'] { display: none; }
  }
  @media (pointer: coarse) {
    .runbtn, .search { height: 40px; }
    .lpill { height: 36px; }
    .pages button { height: 34px; }
  }
`;
