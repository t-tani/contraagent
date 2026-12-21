// A layered graph's styles: the canvas (its toolbar, its column and its frame), the
// grid, the drawing, the nodes and clusters, what floats over the frame, the node
// table and the card.
import { css } from 'lit';

export const graphStyles = css`
  /* A container: the canvas follows the host's width. */
  :host { display: block; container-type: inline-size; }
  /* A column: the canvas, then the line of key hints. A height set on the host is the frame's to fill or give up. */
  .col { display: flex; flex-direction: column; height: 100%; }

  /* The canvas: one panel. The toolbar along its top edge; under it the column (aside) and the frame. */
  .canvas { flex: auto; min-height: 0; display: flex; flex-direction: column; background: var(--panel);
    border: 1px solid var(--line); border-radius: var(--radius-lg); overflow: clip; }
  .bar { flex: none; display: flex; flex-wrap: wrap; align-items: center; gap: 6px 12px; min-height: 40px; box-sizing: border-box;
    padding: 6px 8px 6px 10px; border-bottom: 1px solid var(--line); font-size: var(--font-size-xs); }
  .bar.none { display: none; }
  .bar ::slotted(*) { flex: 1 1 auto; min-width: 0; }
  .views { margin-inline-start: auto; --cae-segmented-height: 24px; }
  .body { flex: auto; min-height: 0; display: flex; }
  /* The column beside the frame: as tall as the frame, its content scrolls inside it (the frame grows to it, up to its most). */
  .side { position: relative; flex: none; width: clamp(200px, 24cqi, 280px); border-inline-end: 1px solid var(--line); }
  .side.none { display: none; }
  .side ::slotted(*) { position: absolute; inset: 0 auto auto 0; width: 100%; max-height: 100%; overflow: auto; box-sizing: border-box; }
  /* A narrow screen: the column above the frame. */
  @container (max-width: 639.98px) {
    .body { flex-direction: column; }
    .side { width: auto; border-inline-end: 0; border-bottom: 1px solid var(--line); }
    .side ::slotted(*) { position: static; max-height: max(240px, 40vh); }
  }
  .main { position: relative; flex: auto; min-width: 0; min-height: 0; display: flex; flex-direction: column; }

  /* One frame for every view: the drawing, the node table and a mark matrix. */
  .frame { flex: auto; position: relative; overflow: hidden; box-sizing: border-box; }
  /* one finger moves the drawing; two fingers still zoom the page (a reader who needs it larger) */
  .gframe { cursor: grab; touch-action: pinch-zoom; }
  .gframe.drag { cursor: grabbing; }
  .stage { position: absolute; left: 0; top: 0; transform-origin: 0 0; }
  /* The grid under the drawing: a fine cross on every tile, the canvas's only pattern. It pans and zooms with the drawing. */
  .grid { position: absolute; inset: 0; width: 100%; height: 100%; pointer-events: none; }
  .grid path { fill: none; stroke: var(--line); stroke-width: 1; }
  .gframe.down { touch-action: pan-y pinch-zoom; }
  /* A view's content fades in when the view changes; the frame stays. */
  .view { animation: view-in 0.1s var(--ease) both; }
  @keyframes view-in { from { opacity: 0; } }
  @media (prefers-reduced-motion: reduce) { .view { animation: none; } }

  /* Over the frame's bottom corners: the legend at the start, the zoom buttons at the end. The whole drawing keeps clear of them. */
  .hud { position: absolute; inset-inline: 8px; bottom: 8px; z-index: 4; display: flex; align-items: flex-end; justify-content: space-between;
    gap: 8px; pointer-events: none; }
  /* The legend: words on the canvas, on a patch of it that what passes under them does not show through. */
  .hud .legend { min-width: 0; gap: 2px 14px; padding: 3px 6px; margin: -3px 0 -3px -6px; border-radius: var(--radius-md); background: var(--panel); }
  .hud .legend > span { display: inline-flex; align-items: center; gap: 6px; }
  .hud .legend .mark { --m: 8px; display: inline-block; cursor: default; animation: none; }
  .hud .legend svg path { stroke: var(--line2); stroke-width: 1.5; fill: none; }
  .hud .legend svg path.dotted { stroke-dasharray: 0.1 4; stroke-linecap: round; stroke-width: 2; }
  /* The zoom buttons: one group floating over the canvas. */
  .tools { pointer-events: auto; flex: none; display: flex; background: var(--panel); border: 1px solid var(--line2); border-radius: var(--radius-md);
    box-shadow: 0 2px 8px color-mix(in srgb, var(--shadow) 30%, transparent); overflow: hidden; }
  .tools button { all: unset; box-sizing: border-box; display: grid; place-items: center; width: 28px; height: 26px; cursor: pointer; color: var(--text-2); }
  .tools button + button { border-inline-start: 1px solid var(--line); }
  .tools button:hover:not(:disabled) { color: var(--text); background: var(--raise); }
  .tools button:focus-visible { outline: var(--focus-width) solid var(--focus); outline-offset: -2px; }
  .tools button:disabled { cursor: default; color: var(--text-muted); opacity: 0.5; }
  .loopchip:focus-visible { outline: var(--focus-width) solid var(--focus); outline-offset: 1px; }

  .dag { position: relative; }
  .dag.unplaced { visibility: hidden; }
  .dag > *, .cluster > .in > * { position: absolute; }
  /* The edges: a line a pixel wide at every zoom. */
  .edges { left: 0; top: 0; pointer-events: none; overflow: visible; z-index: 0; }
  .edges path { fill: none; stroke: var(--line2); stroke-width: 1; vector-effect: non-scaling-stroke; }
  .edges path.dashed { stroke-dasharray: 5 4; }
  .edges path.dotted { stroke-dasharray: 0.1 4; stroke-linecap: round; stroke-width: 2; vector-effect: none; }
  /* A cluster's return to its next round: dotted, lighter than the edges, under the cluster's nodes. */
  .edges path.ret { stroke: var(--text-2); stroke-width: 1.5; stroke-dasharray: 0.1 4; stroke-linecap: round; opacity: 0.8; vector-effect: none; }
  .edges path.ret-tip { fill: var(--text-2); stroke: none; opacity: 0.8; }
  .ic { display: block; flex: none; }
  .loop-ic { color: var(--text-2); }
  /* an icon that names itself in a tooltip */
  .tip-ic { display: inline-flex; line-height: 0; }
  .in-ic { color: var(--text-muted); }

  .stub { z-index: 1; font-family: var(--mono); font-size: var(--font-size-xs); color: var(--text-muted); padding: 2px 8px;
    border-radius: var(--radius-md); border: 1px solid var(--line); background: var(--panel2); white-space: nowrap; }

  /* A cluster: a region of the drawing, drawn with a dashed line, the grid showing through it; a cluster in a cluster a shade
     deeper. Its shade as one colour (--plate) is the patch its label sits on, so the grid does not cross the words. */
  .cluster { z-index: 1; box-sizing: border-box; border-radius: var(--radius-lg); border: 1px dashed var(--line2);
    background: color-mix(in srgb, var(--text-muted) 3%, transparent); --plate: color-mix(in srgb, var(--text-muted) 3%, var(--panel)); }
  .cluster .cluster { --plate: color-mix(in srgb, var(--text-muted) 5.9%, var(--panel)); }
  .cluster .cluster .cluster { --plate: color-mix(in srgb, var(--text-muted) 8.7%, var(--panel)); }
  .cluster > .in { position: absolute; inset: 0; pointer-events: none; }
  .cluster > .in > * { pointer-events: auto; }
  /* Room on the right for the mark of an inner view: the cluster is as wide as its label. */
  .cluster > .hd { position: absolute; left: 11px; top: 6px; display: flex; flex-direction: column; align-items: flex-start; gap: 1px;
    white-space: nowrap; padding-right: 22px; cursor: pointer; background: var(--plate); box-shadow: 0 0 0 3px var(--plate); }
  .cluster > .hd .line { display: flex; align-items: center; gap: 8px; }
  .cluster > .hd .name { display: inline-flex; align-items: center; gap: 5px; }
  .cluster.sel { outline: var(--focus-width) solid var(--accent); outline-offset: 2px; }
  .cluster > .hd .spread { font-size: var(--font-size-xs); color: var(--text-2); font-variant-numeric: tabular-nums; }

  /* A node: a block of two compartments on the canvas, a line around it. Above, on a band of its own, its header: who runs
     it, its name and its count. Under a rule, its marks (or the bar of its counts), the items expected and its notes. */
  .node { z-index: 1; width: max-content; min-width: 120px; box-sizing: border-box; display: flex; flex-direction: column; gap: 0; padding: 0;
    border-radius: var(--radius-md); border: 1px solid var(--line2); background: var(--panel); overflow: hidden; transition: border-color 0.3s;
    cursor: pointer; }
  .node > .hd { padding: 5px 9px; background: var(--panel2); }
  .node > .hd:not(:last-child) { border-bottom: 1px solid var(--line); }
  .node > .lower { display: flex; flex-direction: column; gap: 6px; padding: 7px 9px; }
  .node .nm { display: flex; align-items: center; min-width: 0; gap: 6px; }
  .node .right { display: flex; align-items: center; gap: 8px; }
  /* the toggle at a node's end: its hit area stays inside the node's line */
  .node .right > .tog { margin-inline-end: 0; }
  /* The mark of an inner view: at the top right of a node and of a cluster alike. */
  .cue { display: block; line-height: 0; }
  /* a cluster's toggle: its hit area reaches 2px past its glyph, inside the cue's own box */
  .cluster > .cue { position: absolute; top: 9px; right: 10px; padding: 2px; margin: -2px; }
  /* The open and close control: the inner view's mark, turned into a button. */
  .tog { all: unset; cursor: pointer; display: inline-flex; line-height: 0; padding: 2px; margin: -2px; border-radius: var(--radius-sm); color: var(--text-2); }
  .tog:hover { color: var(--text); background: var(--raise); }
  .tog:focus-visible { outline: var(--focus-width) solid var(--focus); outline-offset: 1px; }
  /* A cluster named by a path: its later parts are links to their own inner views. */
  .cluster > .hd .psep { color: var(--text-muted); font-size: var(--font-size-xs); }
  .cluster > .hd .part { all: unset; cursor: pointer; font-family: var(--mono); font-weight: 600; font-size: var(--font-size-sm); color: var(--text-2);
    overflow: hidden; text-overflow: ellipsis; white-space: nowrap; max-width: 180px; }
  .cluster > .hd .part:hover { color: var(--text); text-decoration: underline; }
  .cluster > .hd .part:focus-visible { outline: var(--focus-width) solid var(--focus); outline-offset: 2px; border-radius: var(--radius-sm); }
  .node.sel { outline: var(--focus-width) solid var(--accent); outline-offset: 2px; }
  /* An inner view: a second card behind the node. */
  .node.drill { box-shadow: 3px 3px 0 -1px var(--panel), 3px 3px 0 0 var(--line2); }
  /* Running or failed tasks in it: its line in their status, and a heavier one along its top. */
  .node[data-look='running'] { --look: var(--status-running); border-color: var(--status-running); }
  .node.drill[data-look='running'] { box-shadow: 3px 3px 0 -1px var(--panel), 3px 3px 0 0 var(--status-running); }
  .node[data-look='failed'] { --look: var(--status-failed); border-color: color-mix(in srgb, var(--status-failed) 65%, var(--line2)); }
  .node:is([data-look='running'], [data-look='failed']) > .hd { box-shadow: inset 0 2px 0 var(--look); }
  .node:focus-within { border-color: var(--text-2); }
  .hd { display: flex; align-items: center; justify-content: space-between; gap: 12px; }
  .name { all: unset; cursor: pointer; font-family: var(--mono); font-weight: 600; font-size: var(--font-size-sm); color: var(--text);
    overflow: hidden; text-overflow: ellipsis; white-space: nowrap; max-width: 180px; }
  .name:hover { text-decoration: underline; }
  .name:focus-visible { outline: var(--focus-width) solid var(--focus); outline-offset: 2px; border-radius: var(--radius-sm); }
  .count { font-size: var(--font-size-xs); color: var(--text-muted); font-variant-numeric: tabular-nums; white-space: nowrap; }
  .node .count { font-family: var(--mono); }
  /* The notes wrap at the node's width, which its header and marks set: they never widen it. */
  .ex { display: flex; flex-wrap: wrap; gap: 0 10px; font-size: var(--font-size-xs); line-height: 1.5; contain: inline-size; }
  :is(.ex, .st) .err { color: var(--status-failed); }
  :is(.ex, .st) .warn { color: var(--status-attention); }
  :is(.ex, .st) .live { color: var(--status-running); }
  :is(.ex, .st) .mut { color: var(--text-muted); }

  /* A node's marks: a grid of status cells, a series at the same place in every node. */
  .marks { display: grid; grid-template-columns: repeat(var(--cols), var(--m)); gap: var(--g); }
  .slot { width: var(--m); height: var(--m); }
  /* Items expected and not here yet: a tag in a dotted line, apart from the marks of what is here. */
  .expected { display: inline-block; align-self: flex-start; width: max-content; padding: 0 5px; border: 1.5px dotted var(--line2); border-radius: var(--radius-sm);
    font-family: var(--mono); font-size: var(--font-size-xs); line-height: 16px; color: var(--text-muted); font-variant-numeric: tabular-nums; }
  .taskchip.sel { outline: var(--focus-width) solid var(--accent); outline-offset: 1px; }
  .hl .mark:not(.on) { opacity: 0.16; }
  /* A lit mark joined to the highlighted series: a ring in the style of the link's edge. */
  .hl .mark.on[data-link] { outline: 1.5px solid var(--text-2); outline-offset: 2px; }
  .hl .mark.on[data-link='dotted'] { outline-style: dotted; }
  .hl .mark.on[data-link='dashed'] { outline-style: dashed; }
  @media (prefers-reduced-motion: reduce) {
    .node { transition: none; }
  }

  .sbar { display: flex; width: 220px; height: 10px; border-radius: var(--radius-sm); overflow: hidden; background: var(--track); gap: 1px; }
  .sbar i { display: block; min-width: 2px; height: 100%; background: var(--tone, var(--line2)); }
  .sbar i:not([data-tone]) { --tone: initial; }
  .sbar i[data-tone='done'] { opacity: 0.85; }
  .sbar i[data-tone='muted'] { opacity: 0.5; }
  .sbar i[data-shape='hatched'] { background: repeating-linear-gradient(135deg, var(--tone-bg) 0 2px, color-mix(in srgb, var(--tone) 60%, transparent) 2px 3px); }
  .sbar i[data-shape='half'] { background: linear-gradient(0deg, var(--tone) 50%, var(--tone-bg) 50%); }
  .fails { display: flex; flex-wrap: wrap; align-items: center; gap: 4px; max-width: 220px; font-size: var(--font-size-xs); color: var(--text-muted); }
  .fails .taskchip { color: var(--status-failed); border-color: color-mix(in srgb, var(--status-failed) 45%, transparent); }
  .fails .taskchip:focus-visible { outline: var(--focus-width) solid var(--text); outline-offset: 1px; }
  .hl .fails .taskchip:not(.on) { opacity: 0.4; }

  /* A mark matrix: centred in the frame, above the band the legend floats over. */
  .mxframe { display: grid; grid-template-columns: minmax(0, 1fr); place-items: center; padding: 14px 16px max(14px, var(--hud, 0px)); }

  .sep { color: var(--text-muted); }

  /* The selection's card: beside the item, joined to it by a pointer, in the accent of the item's outline. It opens over the canvas. */
  .insp { position: absolute; left: 0; top: 0; z-index: 6; width: 280px; max-width: calc(100% - 16px); box-sizing: border-box;
    display: flex; flex-direction: column; gap: 8px; padding: 10px 12px 12px; border-radius: var(--radius-lg);
    border: 1px solid var(--accent); background: var(--panel); font-size: var(--font-size-xs); overflow: visible;
    box-shadow: 0 8px 24px color-mix(in srgb, var(--shadow) 45%, transparent); visibility: hidden;
    animation: insp-in 0.12s var(--ease) both; }
  .insp.placed { visibility: visible; }
  .insp .scroll { display: flex; flex-direction: column; gap: 8px; min-height: 0; overflow: auto; }
  .insp .ptr { position: absolute; width: 10px; height: 10px; background: var(--panel); border: 1px solid var(--accent);
    transform: rotate(45deg); }
  .insp[data-side='right'] .ptr { left: -6px; top: calc(var(--arrow) - 5px); border-top: 0; border-right: 0; }
  .insp[data-side='left'] .ptr { right: -6px; top: calc(var(--arrow) - 5px); border-bottom: 0; border-left: 0; }
  .insp[data-side='below'] .ptr { top: -6px; left: calc(var(--arrow) - 5px); border-bottom: 0; border-right: 0; }
  .insp[data-side='above'] .ptr { bottom: -6px; left: calc(var(--arrow) - 5px); border-top: 0; border-left: 0; }
  /* A narrow screen: a sheet at the canvas's bottom, kept in the window while the canvas is. */
  .insp.sheet { position: sticky; bottom: 8px; width: auto; max-width: none; margin: 0 8px 8px; visibility: visible; }
  .insp.sheet .ptr { display: none; }
  @keyframes insp-in { from { opacity: 0; transform: scale(0.96); } to { opacity: 1; transform: none; } }
  /* The key hints keep their room: the focus moves nothing. */
  .keys { flex: none; margin-top: 6px; font-size: var(--font-size-xs); color: var(--text-muted); visibility: hidden; min-height: 1.5em; }
  .keys span { white-space: nowrap; }
  :host(:focus-within) .keys { visibility: visible; }
  /* Narrow: a key hint may break. */
  @container (max-width: 560px) {
    .keys span { white-space: normal; }
  }
  /* Touch alone: no keys, no line. */
  @media not (any-pointer: fine) { .keys { display: none; } }
  @media (forced-colors: active) {
    .node[data-look='running'], .node[data-look='failed'] { border-width: 2px; }
    .grid { display: none; }
  }

  /* The node table: across the frame's content box, the name and status as wide as their content, the relations sharing the rest. */
  .tframe { overflow: auto; padding: 0 12px var(--hud, 10px); }
  /* As wide as the frame; on a narrow screen it keeps room for its relations and scrolls across inside the frame. */
  table.list { width: 100%; border-collapse: separate; border-spacing: 0; font-size: var(--font-size-xs); font-variant-numeric: tabular-nums; }
  .list th, .list td { text-align: left; vertical-align: middle; padding: 6px 10px; border-bottom: 1px solid var(--line); }
  .list tbody th, .list tbody td { border-bottom-color: var(--line-faint); }
  .list .fit { width: 1%; white-space: nowrap; }
  /* A header is as wide as its words, and stays at the top of the frame. */
  .list thead th { position: sticky; top: 0; z-index: 2; background: var(--panel); color: var(--text-muted); font-weight: 500; font-size: var(--font-size-xs);
    white-space: nowrap; padding-top: 10px; }
  .list tbody th { font-weight: 600; }
  .list td { color: var(--text-2); }
  /* A relation wraps between its names, and keeps room for a name or two (a table cell's own min-width does not hold). */
  .list .rel > span { display: block; min-width: 14ch; }
  .list tbody tr { cursor: pointer; }
  .list tbody tr:hover > * { background-color: var(--panel2); }
  .list tbody tr.sel > * { background-color: var(--accent-bg); }
  .list tbody tr.sel > th { box-shadow: inset 2px 0 0 var(--accent); }
  .list .nm { display: inline-flex; align-items: center; gap: 8px; vertical-align: middle; }
  .list .nm .in-ic { margin-right: -2px; }
  .list .name { max-width: 32ch; }
  .loopchip { display: inline-flex; align-items: center; gap: 4px; font-family: var(--sans); font-weight: 400; }
  .loopchip .ic { color: var(--text-muted); }
  .list .st .n { color: var(--text); }
`;
