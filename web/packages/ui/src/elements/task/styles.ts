// The styles of `ca-task-view`: its header, its view tabs and its panes.
import { css, unsafeCSS, type CSSResult } from 'lit';

/** The tokens and cost table in `w` as blocks: an attempt a block, its name on a line, then its figures in a grid, each under its column's name. */
const usageBlocks = (w: string): CSSResult =>
  unsafeCSS(`
    ${w} { overflow: visible; }
    ${w} .usage, ${w} tbody { display: block; }
    ${w} thead { position: absolute; width: 1px; height: 1px; overflow: hidden; clip: rect(0 0 0 0); white-space: nowrap; }
    ${w} tr { display: grid; grid-template-columns: repeat(auto-fill, minmax(6.5rem, 1fr)); gap: 6px 12px; padding: 8px 0 10px;
      border-bottom: 1px solid var(--line); }
    ${w} td { padding: 0; border: 0; text-align: start; white-space: normal; overflow-wrap: anywhere; }
    ${w} td:first-child, ${w} tr.hop td:first-child { grid-column: 1 / -1; padding: 0; color: var(--text); font-weight: 600; }
    ${w} tr.hop td:first-child { font-weight: 500; }
    ${w} td:empty { display: none; }
    ${w} td[data-label]::before { content: attr(data-label); display: block; color: var(--text-muted); }
    ${w} tr.hop { padding-inline-start: 16px; }
  `);

/**
 * The life view's table `t` as blocks, for a width too narrow for its columns: each row a block, its
 * number and time on the first line, then a line per field, its name before its value; a question
 * or a notice its block beside its time; the values a row has open under it.
 */
const blockRows = (t: string): CSSResult =>
  unsafeCSS(`
    ${t} thead { position: absolute; width: 1px; height: 1px; overflow: hidden; clip: rect(0 0 0 0); white-space: nowrap; }
    ${t}, ${t} tbody { display: block; }
    ${t} tr { display: grid; grid-template-columns: auto minmax(0, 1fr); column-gap: 8px; row-gap: 2px; padding: 8px 2px;
      border-bottom: 1px solid var(--line); }
    ${t} td { display: block; padding: 0; border: 0; }
    ${t} td.n { grid-column: 1; text-align: left; width: auto; }
    ${t} td.at { grid-row: 1; grid-column: 2; justify-self: end; width: auto; }
    ${t} tr[data-item='ask'], ${t} tr[data-item='notice'] { grid-template-columns: minmax(0, 1fr) auto; }
    ${t} tr[data-item='ask'] > td.n:empty, ${t} tr[data-item='notice'] > td.n:empty { display: none; }
    ${t} td.item { grid-column: 1; grid-row: 1; }
    ${t} tr.jrow { padding-top: 0; }
    ${t} tr.jrow > td.n { display: none; }
    ${t} tr.jrow > td { grid-column: 1 / -1; }
    ${t} td[data-label] { grid-column: 1 / -1; display: grid; grid-template-columns: 9ch minmax(0, 1fr); column-gap: 8px; }
    ${t} td[data-label] > .jtoggle { max-width: none; }
    ${t} td[data-label]::before { content: attr(data-label); color: var(--text-muted); font-size: var(--font-size-xs); font-family: var(--mono);
      overflow: hidden; text-overflow: ellipsis; white-space: nowrap; padding-top: 0.15em; }
  `);

export const taskViewStyles = css`
  /* The views come first: a short header, the view tabs, then the view, which takes the rest of the height. The rest
     about the task (.tm-more) opens under the header on a narrow view (a task pane beside a tab's view, a phone) and stands
     beside the views on a wide one. The widths are the element's own (container queries), never the window's. The view
     is at least half as tall as the box around (cqb: the monitor's view, or the task pane), so what is open above it makes
     the box scroll. */
  :host { display: flex; flex-direction: column; flex: 1 0 auto; min-height: 0; position: relative; container-type: inline-size; }
  .tv { flex: 1 1 auto; min-height: 0; display: grid; grid-template-columns: minmax(0, 1fr); grid-template-rows: auto auto auto minmax(0, 1fr); }
  .taskmeta { display: contents; }
  .tm-top { grid-row: 1; }
  .tm-more { grid-row: 2; }
  .tviews { grid-row: 3; }
  .body { grid-row: 4; }
  .body { display: flex; flex-direction: column; min-height: 50cqb; }
  .body > ca-transcript[mode='full'], .body > .pane, .body > .notrans { flex: 1 1 0; min-height: 0; }
  /* a phone on its side (the height is the monitor's view's): the view takes the whole box once the header is scrolled past */
  @container (max-height: 420px) {
    .body { min-height: calc(100cqb - 44px); }
  }

  .tm-top { padding: 0 2px 10px; color: var(--text-2); min-width: 0; }
  .tm-line { font-size: var(--font-size-lg); font-weight: 650; letter-spacing: -0.01em; color: var(--text); display: flex; gap: 8px; align-items: center; min-width: 0; }
  .tm-name { min-width: 0; overflow-wrap: anywhere; display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 2; line-clamp: 2; overflow: hidden; }
  /* the cause behind the state: one line, whole in its tooltip and when the rest is open */
  .verdict { font-size: var(--font-size-xs); color: var(--text-muted); margin-top: 2px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .tm-top.open .verdict { white-space: normal; overflow-wrap: anywhere; }
  .tm-facts { display: flex; align-items: center; gap: 6px; margin-top: 6px; font-size: var(--font-size-xs); color: var(--text-2); font-variant-numeric: tabular-nums;
    white-space: nowrap; }
  .tm-state { font-weight: 600; color: var(--text); }
  .tm-fig { margin-inline-start: 10px; }
  .tm-state[data-tone='failed'], .tm-state[data-tone='attention'] { color: var(--tone); }
  .tm-state[data-tone='muted'] { color: var(--text-muted); }
  /* the facts line opens the rest: a control as wide as its facts, tinted under the pointer */
  .tm-toggle { width: fit-content; max-width: 100%; background: none; border: 0; border-radius: var(--radius-sm); padding: 2px 0; cursor: pointer;
    font: inherit; font-size: var(--font-size-xs); text-align: start; }
  .tm-toggle:hover { color: var(--text); background: var(--raise); box-shadow: 0 0 0 4px var(--raise); }
  .tm-toggle .chev { color: var(--text-muted); font-size: 10px; transition: transform 0.2s var(--ease); }
  .tm-toggle[aria-expanded='true'] .chev { transform: rotate(180deg); }
  .tm-static { display: none; }
  /* the rest, open on a narrow view: a part of the header after a line, no taller than half the box around, which scrolls */
  .tm-more { display: none; border-top: 1px solid var(--line); padding: 2px 2px 10px; color: var(--text-2); max-height: 50cqb; overflow: auto; }
  .tm-more.open { display: block; }
  .tm-more > :first-child { margin-top: 6px; }
  .tm-more .pill { max-width: 100%; white-space: normal; overflow-wrap: anywhere; }
  /* open, the name shows whole */
  .tm-top.open .tm-name { display: block; }
  /* a wide view: the rest stands beside the views, as tall as they are, and scrolls on its own */
  @container (min-width: 1100px) {
    .tv { grid-template-columns: minmax(0, 1fr) 300px; grid-template-rows: auto auto minmax(0, 1fr); column-gap: 20px; }
    /* nothing more about the task: no column for it */
    .tv.solo { grid-template-columns: minmax(0, 1fr); }
    .tm-top { grid-area: 1 / 1; }
    .tviews { grid-area: 2 / 1; }
    .body { grid-area: 3 / 1; }
    /* beside the views: a column after a line, no box */
    .tm-more { display: block; grid-area: 1 / 2 / -1 / 3; contain: size; max-height: none; border: 0; border-inline-start: 1px solid var(--line);
      padding: 0 0 0 16px; }
    .tm-toggle { display: none; }
    .tm-static { display: flex; }
    .verdict { white-space: normal; overflow-wrap: anywhere; display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 2; line-clamp: 2; }
  }
  .verdict[data-tone='failed'], .verdict[data-tone='attention'] { color: var(--tone); }
  .verdict[data-tone='muted'] { color: var(--text-muted); }
  .whos { display: flex; flex-wrap: wrap; align-items: center; gap: 4px 6px; margin-top: 4px; }
  /* the attempts: a line each, its mark in its status colour */
  .runchips { display: grid; gap: 0; margin-top: 6px; }
  .spend { display: flex; flex-wrap: wrap; gap: 0 14px; margin-top: 4px; font-size: var(--font-size-xs); color: var(--text-muted); font-variant-numeric: tabular-nums; }
  .spend.quota { flex-direction: column; gap: 0; }
  .usage-wrap { overflow-x: auto; margin: 4px 0 12px; }
  .confined { margin: 4px 0 8px; }
  /* sized to its content (a full-width table spreads a few numbers far apart); the wrap scrolls when it is wider */
  .usage { width: auto; border-collapse: collapse; font-size: var(--font-size-xs); font-variant-numeric: tabular-nums; }
  .usage th { text-align: right; font-weight: 600; color: var(--text-muted); font-size: var(--font-size-xs); white-space: nowrap;
    padding: 6px 14px; border-bottom: 1px solid var(--line2); vertical-align: bottom; }
  .usage td { text-align: right; padding: 8px 14px; border-bottom: 1px solid var(--line-faint); white-space: nowrap; vertical-align: baseline; }
  .usage th:first-child, .usage td:first-child { padding-left: 4px; }
  .usage td.l.jmono { font-size: var(--font-size-xs); }
  /* the subscription readings wrap at a narrow width rather than push the table past the edge */
  .usage td.l:not(:first-child):not(.jmono) { white-space: normal; min-width: 12ch; }
  .usage th.l, .usage td.l { text-align: left; }
  .usage tr.hop td { padding-top: 4px; padding-bottom: 4px; color: var(--text-muted); }
  .usage tr.hop td:first-child { padding-left: 28px; }
  /* narrower than its columns (a task pane, a phone): the table as blocks (usageBlocks); wider with the usage readings or a worker */
  @container (max-width: 680px) {
    ${usageBlocks('.usage-wrap')}
  }
  @container (max-width: 940px) {
    ${usageBlocks('.usage-wrap.wide')}
  }
  .runchip { font-size: var(--font-size-xs); color: var(--text-2); font-variant-numeric: tabular-nums; }
  .runchip .rc-f + .rc-f { margin-inline-start: 10px; }
  .runchip > [aria-hidden] { display: inline-block; width: 1.2em; font-weight: 700; }
  .runchip.ok > [aria-hidden] { color: var(--status-done); }
  .runchip.part > [aria-hidden] { color: var(--status-attention); }
  .runchip.bad > [aria-hidden] { color: var(--status-failed); }
  .io-fold { margin-top: 6px; }
  .io-fold > summary, .launch > summary { cursor: pointer; color: var(--text-muted); }
  .searches { margin: 4px 0 0; padding-left: 22px; }
  .unread { color: var(--status-attention); margin-top: 4px; }
  .qlink { background: none; border: 0; padding: 0; color: var(--accent); cursor: pointer; text-align: left; font: inherit; }
  .qlink:hover { text-decoration: underline; }

  .tviews { flex: none; display: flex; flex-wrap: wrap; gap: 0 20px; margin: 2px 0 8px; border-bottom: 1px solid var(--line); }
  /* a task pane or a phone: the view tabs stay on one line, and scroll sideways when they do not fit */
  @container (max-width: 640px) {
    .tviews { gap: 0 16px; flex-wrap: nowrap; overflow-x: auto; scrollbar-width: none; }
    .tview { flex: none; white-space: nowrap; }
  }
  @container (max-width: 480px) {
    .tm-line { font-size: var(--font-size-md); }
  }
  .tview { background: none; border: 0; margin-bottom: -1px; color: var(--text-muted); padding: 6px 1px 8px; cursor: pointer; font-weight: 500; }
  .tview:hover { color: var(--text-2); }
  .tview.sel { color: var(--text); font-weight: 600; padding-bottom: 6px; border-bottom: 2px solid var(--accent); }
  .tview .badge { margin-left: 6px; font-family: var(--mono); font-size: var(--font-size-xs); font-weight: 500; color: var(--text-muted); font-variant-numeric: tabular-nums; letter-spacing: -0.03em; }
  /* a question waits for its answer: the count of what was sent and received in the tone of a state needing attention */
  .tview .badge[data-tone] { color: var(--tone); background: var(--tone-bg); border-radius: var(--radius-sm); padding: 0 5px; font-weight: 600;
    border: 1px solid color-mix(in srgb, var(--tone) 45%, transparent); }
  @media (forced-colors: active) {
    .tview .badge[data-tone] { border: 1px solid CanvasText; }
  }

  /* A positioned box: what is placed in it (a screen reader's text) scrolls with it, not past the view's end. */
  .pane { overflow: auto; position: relative; }
  .upstream { margin-bottom: 12px; }
  .up-hd { display: flex; flex-wrap: wrap; align-items: center; gap: 4px 10px; margin: 2px 0 6px; }
  .down { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; margin-bottom: 6px; }
  /* How a task is joined to an earlier one, drawn as the graph draws its edge: given output solid, runs after dotted, created after result dashed. */
  .lineage { font-size: var(--font-size-xs); color: var(--text-2); border: 1.5px solid var(--line2); border-radius: var(--radius-sm); padding: 0 7px; white-space: nowrap; }
  .lineage[data-lineage='after'] { border-style: dotted; }
  .lineage[data-lineage='created_from'] { border-style: dashed; }
  .notrans { border: 1px dashed var(--line2); border-radius: var(--radius-lg); }
  details.upstream > summary { cursor: pointer; list-style: none; }
  details.upstream > summary::-webkit-details-marker { display: none; }
  .params td { vertical-align: top; }
  .from { color: var(--text-muted); white-space: nowrap; }

  /* The life view: a line with the choice of the life, its counts and that the run stopped in it; then one table, the oldest
     item first, a column per field of the rows, a question or a notice a row as wide as the fields: a label, its JSON or its
     text two lines at most, then a line of facts (its answer, who sent it, what became of it), each mark in its status colour. */
  .lifeview .life { display: flex; flex-wrap: wrap; align-items: center; gap: 4px 12px; margin-bottom: 6px; }
  .lifeview .life cae-segmented { --cae-segmented-height: 22px; --cae-segmented-font-size: var(--font-size-xs); --cae-segmented-padding: 0 10px; }
  .erows { width: 100%; border-collapse: collapse; font-size: var(--font-size-sm); }
  .erows th { text-align: left; font-weight: 600; color: var(--text-muted); font-size: var(--font-size-xs); white-space: nowrap;
    padding: 4px 8px; border-bottom: 1px solid var(--line2); vertical-align: bottom; }
  .erows td { padding: 4px 8px; border-bottom: 1px solid var(--line-faint); vertical-align: top; overflow-wrap: anywhere; color: var(--text); }
  .erows th:first-child, .erows td:first-child { padding-left: 2px; }
  .erows .n, .erows .at { color: var(--text-muted); font-size: var(--font-size-xs); font-variant-numeric: tabular-nums; white-space: nowrap; }
  .erows .n { text-align: right; width: 1%; }
  .erows .at { width: 1%; }
  .erows .carried { margin-right: 6px; padding: 0 4px; border: 1px solid var(--line2); border-radius: var(--radius-sm); }
  .erows .ev.jmono { display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 3; line-clamp: 3; overflow: hidden; }
  .erows td.item { line-height: 1.4; }
  .item .l1 { display: flex; align-items: baseline; gap: 8px; min-width: 0; }
  .item .l2 { display: flex; flex-wrap: wrap; align-items: baseline; gap: 0 12px; color: var(--text-2); font-size: var(--font-size-xs);
    font-variant-numeric: tabular-nums; }
  .item .l2 > span { display: inline-flex; align-items: baseline; gap: 8px; min-width: 0; }
  .item .lbl { flex: none; color: var(--text-muted); font-size: var(--font-size-xs); font-weight: 600; }
  .item .ev.jmono, .item .ntext { min-width: 0; display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 2; line-clamp: 2;
    overflow: hidden; }
  .item .ev.refused, tr[data-state='refused'] .ntext { color: var(--text-2); }
  .item .nid { overflow-wrap: anywhere; }
  .item .st .mk { font-weight: 700; }
  .item .st[data-state='handed'] .mk { color: var(--status-done); }
  .item .st[data-state='refused'] .mk { color: var(--status-failed); }
  .item .st[data-state='waiting'] .mk { color: var(--text-muted); }
  .item .st[data-state='asked'] .mk { color: var(--status-attention); }
  /* the question that waits for its answer, tinted until the answer comes; in forced colours, a line before it */
  .erows tr[data-state='asked'] { background: var(--status-attention-bg); }
  @media (forced-colors: active) {
    .erows tr[data-state='asked'] > td:first-child { border-inline-start: 3px solid CanvasText; }
  }
  /* what arrived a moment ago: a tint that fades, to the waiting question's own tint for one */
  .erows tbody tr[data-fresh] { animation: rowin 1.4s var(--ease); }
  .erows tbody tr[data-fresh][data-state='asked'] { animation-name: asked-in; }
  @keyframes asked-in { from { background: color-mix(in srgb, var(--text) 10%, var(--status-attention-bg)); } }
  /* A JSON value that opens: the value on one line, cut at two (three in a field), is the button; open, it stays tinted, and
     its formatted text stands under it on a well, selectable, with a button at its corner that copies it. A field's text
     takes a line under its row, as wide as the row, after the field's name. */
  .jtoggle { display: block; min-width: 0; max-width: 100%; padding: 0; border: 0; border-radius: var(--radius-sm); background: none;
    color: inherit; font: inherit; line-height: inherit; text-align: start; cursor: pointer; }
  /* the tint reaches past the text without moving it */
  .jtoggle:hover, .jtoggle[aria-expanded='true'] { background: var(--raise); box-shadow: 0 0 0 3px var(--raise); }
  /* in a column of the table, a value asks for no more width than 40 characters: the strings beside it keep theirs */
  .erows td[data-label] > .jtoggle { max-width: 40ch; }
  .jblock { display: grid; grid-template-columns: minmax(0, 1fr); margin: 6px 0; }
  .jblock.named { grid-template-columns: 9ch minmax(0, 1fr); column-gap: 8px; }
  .jblock + .jblock { margin-top: 8px; }
  .jname { color: var(--text-muted); font-size: var(--font-size-xs); padding-top: 7px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .jwell { position: relative; min-width: 0; background: var(--well); border: 1px solid var(--line); border-radius: var(--radius-md); }
  .jwell pre { margin: 0; padding: 6px 36px 6px 8px; white-space: pre-wrap; overflow-wrap: anywhere; color: var(--text); line-height: 1.5; }
  .erows tr.jrow > td { padding-top: 0; }
  .jcopy { position: absolute; top: 4px; inset-inline-end: 4px; display: inline-flex; align-items: center; justify-content: center; gap: 4px;
    height: 24px; min-width: 24px; padding: 0 4px; border: 0; border-radius: var(--radius-sm); background: none; color: var(--text-muted);
    cursor: pointer; font: inherit; font-size: var(--font-size-xs); }
  .jcopy:hover { background: var(--raise); color: var(--text); }
  .jcopy .ic { width: 14px; height: 14px; }
  /* for a moment after a copy, its result in words, on the well over the text */
  .jcopy.said { background: var(--well); }
  .jcopy.said .mk { font-weight: 700; }
  .jcopy.said [data-done='true'] .mk { color: var(--status-done); }
  .jcopy.said [data-done='false'] .mk { color: var(--status-failed); }
  /* a phone, or a task pane for rows of more than three fields: each row a block (blockRows) */
  @container (max-width: 560px) {
    ${blockRows('.erows')}
  }
  @container (max-width: 760px) {
    ${blockRows('.erows.many')}
  }
`;
