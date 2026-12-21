import { css } from 'lit';

export const transcriptStyles = css`
  :host { display: flex; flex-direction: column; flex: 1 1 auto; min-height: 0; position: relative; container-type: inline-size; }
  :host([mode='none']) { display: none; }
  :host([mode='tabs']) { flex: none; }
  :host([mode='tabs']) .scroller, :host([mode='tabs']) .newer, :host([mode='tabs']) .tools { display: none; }

  /* above the content: the section picker, then what the section shown holds at its end of the line */
  .bar { flex: none; display: flex; flex-wrap: wrap; align-items: center; gap: 6px 16px; margin: 0 0 10px; }
  /* a switch: a quiet trough of the sections, the one shown on the panel's surface with a line round it (the view tabs above
     carry the accent's line) */
  .rounds { display: inline-flex; flex-wrap: wrap; align-items: center; gap: 2px; padding: 2px; background: var(--well); border-radius: var(--radius-md); }
  .stab { padding: 2px 10px; border: 0; border-radius: calc(var(--radius-md) - 2px); background: transparent; color: var(--text-muted);
    cursor: pointer; font-size: var(--font-size-xs); display: inline-flex; align-items: center; }
  .stab:hover { color: var(--text); }
  .stab.sel { background: var(--panel); box-shadow: inset 0 0 0 1px var(--line2); color: var(--text); }
  .stab-m { font-family: var(--mono); font-size: var(--font-size-xs); color: var(--text-muted); margin-left: 4px; }
  /* on the selected tab's tint, the secondary words take the secondary text colour, which reads on it */
  .stab.sel .stab-m { color: var(--text-2); }
  .stab .dot { width: 6px; height: 6px; margin-left: 6px; }
  .stab .mk { margin-right: 4px; }
  .stab .mk.ok { color: var(--status-done); }
  .stab .mk.bad { color: var(--status-failed); }
  .tools { display: flex; flex-wrap: wrap; align-items: center; gap: 6px 12px; margin-inline-start: auto; font-size: var(--font-size-xs); }
  .fails { color: var(--text-2); white-space: nowrap; }
  .fails .x { color: var(--status-failed); font-weight: 700; margin-right: 5px; }
  .tbtn { display: inline-flex; align-items: center; gap: 5px; padding: 2px 9px; border: 1px solid var(--line2); border-radius: var(--radius-md);
    background: var(--card); color: var(--text-2); cursor: pointer; font-size: var(--font-size-xs); white-space: nowrap; }
  .tbtn:hover { color: var(--text); background: var(--raise); }
  .tbtn.all[aria-expanded='false'] .chev, .dtog[aria-expanded='false'] .chev, .gh[aria-expanded='false'] .chev { transform: rotate(-90deg); }
  .chev { flex: none; transition: transform 0.15s; }
  @media (forced-colors: active) {
    .rounds { border: 1px solid CanvasText; }
    .stab.sel { outline: 2px solid Highlight; outline-offset: -2px; }
  }

  /* the transcript is the page's own text: no frame around it */
  .scroller { flex: 1 1 auto; min-height: 0; overflow: auto; padding: 0 2px 12px 0; font-size: var(--font-size-sm); overflow-anchor: none; }
  .scroller:focus-visible { outline-offset: -2px; }
  .earlier { padding: 2px 0 10px 30px; }
  .back { background: var(--card); border: 1px solid var(--line2); border-radius: var(--radius-md); padding: 3px 10px; cursor: pointer;
    color: var(--text-2); font-size: var(--font-size-xs); }
  .back:hover { color: var(--text); background: var(--raise); }
  .back[aria-disabled='true'] { cursor: progress; color: var(--text-muted); background: var(--card); }

  /*
   * The line of time: a column at the start of each row holds a piece of the line, the row's mark, and
   * the line again down to the row's end, so the pieces meet from row to row. --lead is how far down the
   * row its first line of text sits; --mk the mark's size.
   */
  .spine { display: flex; flex-direction: column; }
  .row { display: grid; grid-template-columns: 20px minmax(0, 1fr); column-gap: 10px; --lead: 15px; --mk: 8px; }
  .gut { display: flex; flex-direction: column; align-items: center; }
  .gut::before, .gut::after { content: ''; width: 1px; background: var(--line2); }
  .gut::before { flex: none; height: max(0px, calc(var(--lead) - var(--mk) / 2 - 3px)); }
  .gut::after { flex: 1 1 0; margin-top: 3px; }
  .spine > .row:first-child > .gut::before, .spine > .row:last-child > .gut::after { visibility: hidden; }
  .mk { flex: none; box-sizing: border-box; width: var(--mk); height: var(--mk); margin-top: 3px; display: grid; place-items: center;
    font-style: normal; color: var(--text-muted); }
  .mk > svg { display: block; }
  /* an item that arrived a moment ago: a short tint that fades */
  .row.fresh > :not(.gut) { animation: rowin 1.2s ease-out; }

  /* the session's start: who ran it and its folded texts, on one line */
  .head { --mk: 8px; --lead: 13px; }
  .head .mk { background: var(--text-muted); transform: rotate(45deg); border-radius: 1px; }
  .hb { min-width: 0; padding: 2px 0 12px; }
  .hline { display: flex; flex-wrap: wrap; align-items: baseline; gap: 2px 16px; line-height: 22px; font-size: var(--font-size-xs); }
  .fact-l { color: var(--text-muted); margin-right: 2px; }
  .fact-v { color: var(--text); font-weight: 600; }
  .fact:is(.mono, .quiet) .fact-v { font-family: var(--mono); }
  .fact.quiet .fact-v { color: var(--text-2); font-weight: 500; }
  .dtog { display: inline-flex; align-items: center; gap: 4px; background: none; border: 0; border-radius: var(--radius-sm); padding: 0 4px; margin: 0 -4px;
    color: var(--text-muted); cursor: pointer; font-size: var(--font-size-xs); }
  .dtog:hover, .dtog[aria-expanded='true'] { color: var(--text); }
  .dtog:hover { background: var(--raise); }
  .dbox { position: relative; margin-top: 6px; }
  /* a command line in a well; prose as its renderer draws it, the copy button beside it */
  .dbox.code { padding: 8px 40px 8px 12px; background: var(--well); border: 1px solid var(--line); border-radius: var(--radius-md); }
  .dbox.text { padding-right: 32px; }
  .dbox > .cp { position: absolute; top: 6px; right: 6px; }
  .dbox.text > .cp { top: 0; right: 0; }
  .inv-cmd { font-family: var(--mono); font-size: var(--font-size-xs); white-space: pre-wrap; word-break: break-all; margin: 0; max-height: 160px; overflow: auto; color: var(--text); }

  /* a prompt, a message, reasoning, an event */
  .msg > .bd { min-width: 0; padding: 6px 0 10px; }
  .hd { font-size: var(--font-size-xs); font-weight: 600; color: var(--text-muted); }
  .msg .hd + .meta { margin-left: 8px; }
  .tx { color: var(--text); line-height: 1.55; word-break: break-word; }
  .tx pre, .tx code { white-space: pre-wrap; }
  .tx pre { margin: 0 0 4px; }
  /* the agent's own words: prose, at a length a line reads well */
  .say { --lead: 17px; }
  .say > .bd { max-width: 92ch; font-size: var(--font-size-md); }
  .say .mk { background: var(--text-2); border-radius: 50%; }
  .think { --lead: 14px; }
  .think .mk { border: 1.5px solid var(--text-muted); border-radius: 50%; }
  .think .tx { color: var(--text-2); max-width: 92ch; }
  .prompt, .event { --lead: 14px; }
  .prompt .mk { border: 1.5px solid var(--text-muted); border-radius: 1px; }
  .prompt > .bd, .event > .bd { padding: 4px 0 8px; }
  .event { --mk: 10px; }
  .event .meta { margin-left: 8px; }

  /* a line of the agent's own log */
  .sysline { --mk: 5px; --lead: 11px; font-size: var(--font-size-xs); color: var(--text-muted); font-family: var(--mono); }
  .sysline .mk { background: var(--text-muted); border-radius: 50%; }
  .sysline > .tx { color: var(--text-muted); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; padding: 2px 0 4px; line-height: 18px; }

  /*
   * A tool call: a small square on the line, in its status colour while it runs, once it failed or when it
   * was interrupted; the tool's icon before its name tells the tool, in a neutral colour (a colour is a status).
   */
  .toolcard, .group { --mk: 5px; --lead: 13px; }
  .toolcard .mk { background: var(--line2); }
  .toolcard.run .mk { background: var(--status-running); }
  .toolcard.err .mk { background: var(--status-failed); }
  .toolcard.int .mk { background: var(--status-attention); }
  .tic { display: inline-block; vertical-align: -1px; margin-inline-end: 6px; color: var(--text-muted); }
  .card { position: relative; min-width: 0; padding: 1px 0; margin-inline-start: -8px; }
  /* a call that runs or failed: a line along its start in its status colour; one that runs pulses slowly */
  .toolcard:is(.run, .err) .card::before { content: ''; position: absolute; inset-block: 1px; inset-inline-start: 0; width: 2px; border-radius: 1px;
    background: var(--status-failed); }
  .toolcard.run .card::before { background: var(--status-running); animation: edge 2.4s ease-in-out infinite; }
  @keyframes edge { 0%, 100% { opacity: 1; } 50% { opacity: 0.35; } }
  .toolcard.revealed .th { outline: 1px solid var(--accent); outline-offset: -1px; }
  .th { display: flex; gap: 10px; align-items: baseline; padding: 2px 8px; line-height: 20px; border-radius: var(--radius-md); cursor: pointer; }
  .th:hover { background: var(--raise); }
  .tn { font-family: var(--mono); font-weight: 600; flex: none; }
  .tp { font-family: var(--mono); font-size: var(--font-size-xs); color: var(--text); flex: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  /* a path: its directories give way, its file name stays whole */
  .tp.path { display: flex; }
  .tp-a { flex: 0 1 auto; min-width: 3ch; overflow: hidden; text-overflow: ellipsis; color: var(--text-2); }
  .tp-z { flex: none; }
  .ti { color: var(--text-muted); font-size: var(--font-size-xs); flex: none; max-width: 35%; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .st-run, .st-err, .st-int { flex: none; white-space: nowrap; font-size: var(--font-size-xs); }
  .st-run { color: var(--status-running); display: inline-flex; gap: 8px; }
  .st-run .num { color: var(--text-2); }
  .st-err { color: var(--status-failed); }
  .st-int { color: var(--status-attention); }
  .tb { margin: 2px 0 8px 8px; padding: 4px 10px; border: 1px solid var(--line); border-radius: var(--radius-md); background: var(--well); }
  .tb pre { white-space: pre-wrap; word-break: break-word; margin: 4px 0; font-family: var(--mono); font-size: var(--font-size-xs); }
  /* a command or an output, its copy button at its top right */
  .blk { position: relative; padding-block: 2px; }
  .blk + .blk { border-top: 1px solid var(--line); }
  .blk > pre, .blk > .fold > pre { padding-right: 32px; }
  .blk > .cp { position: absolute; top: 3px; right: -4px; z-index: 1; }
  .fold { max-height: 220px; overflow: hidden; position: relative; }
  .fold.open { max-height: none; }
  .foldbtn { cursor: pointer; color: var(--accent); font-size: var(--font-size-xs); background: none; border: 0; padding: 0 0 4px; font-family: inherit; }
  /* a copy button: quiet until pointed at, so the text it copies stays what is read */
  .cp { display: inline-grid; place-items: center; min-width: 24px; height: 22px; padding: 0 5px; border: 1px solid var(--well); border-radius: var(--radius-md);
    background: var(--well); color: var(--text-muted); cursor: pointer; font-size: var(--font-size-xs); white-space: nowrap; }
  .cp:hover, .cp:focus-visible { color: var(--text); border-color: var(--line2); }
  .cp.said { color: var(--text-2); border-color: var(--line); }
  .wq { font-size: var(--font-size-xs); margin: 2px 0 6px; }
  .wq b { font-family: var(--mono); font-weight: 600; }
  .wl { color: var(--text-muted); font-size: var(--font-size-xs); margin-right: 6px; }
  .links { margin: 0 0 6px; padding-left: 30px; font-size: var(--font-size-xs); }
  .links li { margin: 2px 0; overflow-wrap: anywhere; }
  .links a { color: var(--accent); text-decoration: none; }
  .links a:hover { text-decoration: underline; }
  .rawfold > summary { cursor: pointer; color: var(--text-muted); font-size: var(--font-size-xs); }
  .plink { color: var(--accent); text-decoration: none; font-family: var(--mono); overflow-wrap: anywhere; }
  .plink:hover { text-decoration: underline; }
  .host { color: var(--text-muted); font-family: var(--mono); font-size: var(--font-size-xs); margin-left: 6px; }

  /* calls that only read, folded into one line: the square of a call in a square's line */
  .group .mk { background: var(--line2); outline: 1px solid var(--line2); outline-offset: 1px; }
  .gh { justify-self: start; display: inline-flex; align-items: center; gap: 12px; margin: 1px 0 1px -8px; padding: 2px 10px 2px 8px; line-height: 20px;
    border: 0; border-radius: var(--radius-md); background: none; color: var(--text-2); cursor: pointer; font-size: var(--font-size-xs); }
  .gh:hover { background: var(--raise); color: var(--text); }
  .gh .chev { margin-right: -6px; color: var(--text-muted); }

  /* how the section ended: its mark in its status colour, its words in the text's */
  .verdict { --mk: 10px; --lead: 15px; }
  .verdict .mk { color: var(--tone, var(--text-muted)); }
  .verdict > .bd { padding: 6px 0 10px; font-size: var(--font-size-xs); color: var(--text); }
  .verdict b { display: block; font-size: var(--font-size-sm); margin-bottom: 2px; }
  .verdict ul { margin: 4px 0 2px; padding-left: 16px; font-family: var(--mono); color: var(--text-2); }
  .verdict li { margin: 2px 0; overflow-wrap: anywhere; }

  /* the live end: what runs now, and for how long */
  .live { --lead: 14px; }
  .live .mk { background: var(--status-running); border-radius: 50%; animation: edge 1.6s ease-in-out infinite; }
  .live > .bd { display: flex; flex-wrap: wrap; align-items: baseline; gap: 2px 12px; padding: 4px 0 8px; color: var(--text-2); font-size: var(--font-size-xs); min-width: 0; }
  .ln, .ls { font-family: var(--mono); }
  .ln { color: var(--text); font-weight: 600; }
  .ls { min-width: 0; flex: 0 1 auto; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
  .el { color: var(--text-2); }

  /* what arrived below while the reader was scrolled up: a button over the content, at the bottom */
  .newer { position: absolute; left: 50%; bottom: 16px; transform: translateX(-50%); z-index: 5; cursor: pointer; padding: 5px 14px; max-width: calc(100% - 32px);
    overflow: hidden; text-overflow: ellipsis; white-space: nowrap; border-radius: var(--radius-md); border: 1px solid var(--line2); background: var(--panel);
    color: var(--text); font-size: var(--font-size-xs); font-weight: 600; box-shadow: 0 6px 20px var(--shadow); }
  .newer:hover { background: var(--raise); }

  /* forced colours take fills away: the line, the marks and the status edges are drawn in system colours */
  @media (forced-colors: active) {
    .gut::before, .gut::after { background: none; width: 0; border-inline-start: 1px solid GrayText; }
    .mk { forced-color-adjust: none; color: CanvasText; }
    :is(.head, .say, .sysline, .live) .mk { background: CanvasText; }
    :is(.toolcard, .group) .mk { background: GrayText; outline-color: GrayText; }
    .toolcard:is(.run, .err, .int) .mk { background: CanvasText; }
    /* an svg keeps a colour of its own in forced colours: the icon takes the text's */
    .tic { color: CanvasText; }
    :is(.think, .prompt) .mk { border-color: CanvasText; }
    .toolcard:is(.run, .err) .card { border-inline-start: 2px solid CanvasText; }
    .toolcard:is(.run, .err) .th { padding-inline-start: 8px; }
    .card::before { display: none; }
  }

  /* a phone: a tool's argument gets a line of its own, and what the agent meant by a call shows when its card is open */
  @container (max-width: 520px) {
    .row { column-gap: 8px; grid-template-columns: 16px minmax(0, 1fr); }
    .earlier { padding-left: 24px; }
    .th { flex-wrap: wrap; row-gap: 0; }
    .ti { flex: 1 1 0; max-width: none; text-align: end; }
    .ti.intent { visibility: hidden; }
    .st-run, .st-err, .st-int { margin-left: auto; }
    .th[aria-expanded='true'] .ti.intent { visibility: visible; order: 2; flex-basis: 100%; max-width: none; text-align: start; white-space: normal; }
    .tp { order: 1; flex: 1 1 100%; white-space: normal; overflow-wrap: anywhere;
      display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 2; line-clamp: 2; }
    /* a path: its file name, the directories left out (the open card has the whole path) */
    .tp.path { order: 1; flex: 1 1 100%; }
    .tp-a { display: none; }
    .tp-z::before { content: '…'; content: '…' / ''; color: var(--text-muted); }
    .tools { margin-inline-start: 0; }
  }
`;
