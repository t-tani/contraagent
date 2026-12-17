// The styles of `ca-task-view`: its header, its view tabs and its panes.
import { css } from 'lit';

export const taskViewStyles = css`
  /* The views come first: a short header, the view tabs, then the view, which takes the rest of the height. The rest
     about the task (.tm-more) opens under the header on a narrow view and stands beside the views on a wide one. The view
     is at least half as tall as the box around (cqb: the monitor's view), so what is open above it makes the box scroll. */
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

  .tm-top { padding: 0 2px 6px; color: var(--text-2); min-width: 0; }
  .tm-line { font-size: var(--font-size-lg); font-weight: 650; letter-spacing: -0.01em; color: var(--text); display: flex; gap: 8px; align-items: center; min-width: 0; }
  .tm-name { min-width: 0; overflow-wrap: anywhere; display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 2; line-clamp: 2; overflow: hidden; }
  .tm-av { width: 22px; height: 22px; border-radius: var(--radius-md); display: grid; place-items: center; font-size: var(--font-size-xs); flex: none;
    background: var(--agent-bg); color: var(--agent); }
  .tm-av.py { background: var(--raise); color: var(--text-muted); box-shadow: none; }
  /* the cause behind the state: one line, whole in its tooltip and when the rest is open */
  .verdict { font-size: var(--font-size-xs); color: var(--text-muted); margin-top: 2px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .tm-top.open .verdict { white-space: normal; overflow-wrap: anywhere; }
  .tm-facts { display: flex; align-items: center; gap: 6px; margin-top: 3px; font-size: var(--font-size-xs); color: var(--text-2); font-variant-numeric: tabular-nums;
    white-space: nowrap; }
  .tm-state { font-weight: 600; color: var(--text); }
  .tm-fig { margin-inline-start: 10px; }
  .tm-state[data-tone='failed'], .tm-state[data-tone='attention'] { color: var(--tone); }
  .tm-state[data-tone='muted'] { color: var(--text-muted); }
  .tm-toggle { background: none; border: 0; padding: 2px 0; cursor: pointer; font: inherit; font-size: var(--font-size-xs); text-align: start; }
  .tm-toggle:hover { color: var(--text); }
  .tm-toggle .chev { color: var(--text-muted); font-size: 10px; transition: transform 0.2s var(--ease); }
  .tm-toggle[aria-expanded='true'] .chev { transform: rotate(180deg); }
  .tm-static { display: none; }
  /* the rest, open on a narrow view: a box under the header no taller than half the monitor's view, which scrolls */
  .tm-more { display: none; background: var(--panel); border: 1px solid var(--line);
    border-radius: var(--radius-lg); padding: 4px 12px 10px; margin: 0 0 8px; color: var(--text-2); max-height: 50cqb; overflow: auto; }
  .tm-more.open { display: block; }
  .tm-more > :first-child { margin-top: 6px; }
  .tm-more .pill { max-width: 100%; white-space: normal; overflow-wrap: anywhere; }
  /* open, the name shows whole */
  .tm-top.open .tm-name { display: block; }
  /* a wide view: the rest stands beside the views, as tall as they are, and scrolls on its own */
  @container (min-width: 1100px) {
    .tv { grid-template-columns: minmax(0, 1fr) 300px; grid-template-rows: auto auto minmax(0, 1fr); column-gap: 20px; }
    .tm-top { grid-area: 1 / 1; }
    .tviews { grid-area: 2 / 1; }
    .body { grid-area: 3 / 1; }
    /* beside the views: a column after a line, no box */
    .tm-more { display: block; grid-area: 1 / 2 / -1 / 3; contain: size; max-height: none; margin: 0;
      background: none; border: 0; border-inline-start: 1px solid var(--line); border-radius: 0; padding: 0 0 0 16px; }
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
  .usage td { text-align: right; padding: 8px 14px; border-bottom: 1px solid var(--line); white-space: nowrap; vertical-align: baseline; }
  .usage th:first-child, .usage td:first-child { padding-left: 4px; }
  .usage td.l.jmono { font-size: var(--font-size-xs); }
  /* the subscription readings wrap at a narrow width rather than push the table past the edge */
  .usage td.l:not(:first-child):not(.jmono) { white-space: normal; min-width: 12ch; }
  .usage th.l, .usage td.l { text-align: left; }
  .usage tr.hop td { padding-top: 4px; padding-bottom: 4px; color: var(--text-muted); }
  .usage tr.hop td:first-child { padding-left: 28px; }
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
  /* a phone: the view tabs stay on one line, and scroll sideways when they do not fit */
  @container (max-width: 480px) {
    .tm-line { font-size: var(--font-size-md); }
    .tviews { gap: 0 16px; flex-wrap: nowrap; overflow-x: auto; scrollbar-width: none; }
    .tview { flex: none; white-space: nowrap; }
  }
  .tview { background: none; border: 0; margin-bottom: -1px; color: var(--text-muted); padding: 6px 1px 8px; cursor: pointer; font-weight: 500; }
  .tview:hover { color: var(--text-2); }
  .tview.sel { color: var(--text); font-weight: 600; padding-bottom: 6px; border-bottom: 2px solid var(--accent); }
  .tview .badge { margin-left: 6px; font-size: var(--font-size-xs); font-weight: 500; color: var(--text-muted); font-variant-numeric: tabular-nums; }

  /* A positioned box: what is placed in it (a screen reader's text) scrolls with it, not past the view's end. */
  .pane { overflow: auto; position: relative; }
  .upstream { margin-bottom: 12px; }
  .up-hd { display: flex; flex-wrap: wrap; align-items: center; gap: 4px 10px; margin: 2px 0 6px; }
  .down { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; margin-bottom: 6px; }
  /* How a task is joined to an earlier one, drawn as the graph draws its edge: given output solid, runs after dotted, created after result dashed. */
  .lineage { font-size: var(--font-size-xs); color: var(--text-2); border: 1.5px solid var(--line2); border-radius: var(--radius-pill); padding: 0 7px; white-space: nowrap; }
  .lineage[data-lineage='after'] { border-style: dotted; }
  .lineage[data-lineage='created_from'] { border-style: dashed; }
  .notrans { border: 1px dashed var(--line2); border-radius: var(--radius-lg); }
  details.upstream > summary { cursor: pointer; list-style: none; }
  details.upstream > summary::-webkit-details-marker { display: none; }
  .params td { vertical-align: top; }
  .from { color: var(--text-muted); white-space: nowrap; }

  /* The emitted rows: a table, the newest row first, a column per field; a long value wraps, a JSON one stops at three lines.
     A life of rows, when there are several or the run stopped in it, opens with a line: its start of the run, then that the run stopped. */
  .emitted > section + section { margin-top: 12px; }
  .emitted .life { display: flex; flex-wrap: wrap; align-items: baseline; gap: 0 10px; margin-bottom: 2px; }
  .emitted .life .sect-h { margin: 0; }
  .erows { width: 100%; border-collapse: collapse; font-size: var(--font-size-sm); }
  .erows th { text-align: left; font-weight: 600; color: var(--text-muted); font-size: var(--font-size-xs); white-space: nowrap;
    padding: 4px 8px; border-bottom: 1px solid var(--line2); vertical-align: bottom; }
  .erows td { padding: 4px 8px; border-bottom: 1px solid var(--line); vertical-align: top; overflow-wrap: anywhere; color: var(--text); }
  .erows th:first-child, .erows td:first-child { padding-left: 2px; }
  .erows .n, .erows .at { color: var(--text-muted); font-size: var(--font-size-xs); font-variant-numeric: tabular-nums; white-space: nowrap; }
  .erows .n { text-align: right; width: 1%; }
  .erows .at { width: 1%; }
  .erows .carried { margin-right: 6px; padding: 0 4px; border: 1px solid var(--line2); border-radius: var(--radius-sm); }
  .erows .ev.jmono { display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 3; line-clamp: 3; overflow: hidden; }
  /* a phone: each row a block, its number and time on the first line, then a line per field, its name before its value */
  @container (max-width: 560px) {
    .erows thead { position: absolute; width: 1px; height: 1px; overflow: hidden; clip: rect(0 0 0 0); white-space: nowrap; }
    .erows, .erows tbody { display: block; }
    .erows tr { display: grid; grid-template-columns: auto minmax(0, 1fr); column-gap: 8px; row-gap: 2px; padding: 8px 2px;
      border-bottom: 1px solid var(--line); }
    .erows td { display: block; padding: 0; border: 0; }
    .erows td.n { grid-column: 1; text-align: left; width: auto; }
    .erows td.at { grid-row: 1; grid-column: 2; justify-self: end; width: auto; }
    .erows td[data-label] { grid-column: 1 / -1; display: grid; grid-template-columns: 9ch minmax(0, 1fr); column-gap: 8px; }
    .erows td[data-label]::before { content: attr(data-label); color: var(--text-muted); font-size: var(--font-size-xs); font-family: var(--mono);
      overflow: hidden; text-overflow: ellipsis; white-space: nowrap; padding-top: 0.15em; }
  }

  /* The questions: the emitted rows' table, a question and its answer two lines of JSON at most, the answer's state and its
     handing in words after a mark in its status colour, the handing kept on one line. */
  .asks .ev.jmono { -webkit-line-clamp: 2; line-clamp: 2; }
  .asks .ev.refused { color: var(--text-muted); }
  .asks th.hd, .asks td.hd { width: 1%; white-space: nowrap; }
  .asks td.hd { color: var(--text-2); font-size: var(--font-size-xs); font-variant-numeric: tabular-nums; }
  .asks .st .mk { font-weight: 700; }
  .asks .st[data-state='handed'] .mk { color: var(--status-done); }
  .asks .st[data-state='refused'] .mk { color: var(--status-failed); }
  .asks .st[data-state='waiting'] .mk { color: var(--text-muted); }
  .asks .st[data-state='asked'] .mk { color: var(--status-attention); }
  /* a phone: the handing is one more line of its row's block, as wide as the block */
  @container (max-width: 560px) {
    .asks td.hd { width: auto; }
  }

  /* The notices: a short timeline in the rest about the task, a notice its text (two lines at most, the time at the end of
     the first), then who sent it, its id and what became of it, its mark in its status colour. */
  .notices { margin-top: 10px; }
  .notices .nh { margin: 0 0 2px; font-size: var(--font-size-xs); font-weight: 600; color: var(--text-2); }
  .ntl { list-style: none; margin: 0; padding: 0; display: grid; gap: 4px; }
  .nt { min-width: 0; border-inline-start: 2px solid var(--line2); padding-inline-start: 6px; line-height: 1.4; }
  .nt .nhead { display: flex; align-items: baseline; gap: 8px; }
  .nt .ntext { flex: 1; min-width: 0; color: var(--text); font-size: var(--font-size-xs); overflow-wrap: anywhere; display: -webkit-box;
    -webkit-box-orient: vertical; -webkit-line-clamp: 2; line-clamp: 2; overflow: hidden; }
  .nt .nat { flex: none; }
  .nt .meta { font-variant-numeric: tabular-nums; }
  .nt .mk { font-weight: 700; }
  .nt .nid { overflow-wrap: anywhere; }
  .nt[data-state='handed'] .mk { color: var(--status-done); }
  .nt[data-state='refused'] .mk { color: var(--status-failed); }
  .nt[data-state='refused'] .ntext { color: var(--text-2); }
  .nt[data-state='waiting'] .mk { color: var(--text-muted); }
  .nlife { margin-top: 2px; line-height: 1.4; }
`;
