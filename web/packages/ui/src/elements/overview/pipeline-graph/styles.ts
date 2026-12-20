// The pipeline graph's own styles: the lines above the canvas (a missing layer, the
// forecast), and what it renders into the generic graph's slots: the toolbar's start
// (where the layer is, the pinned unit, the outline's control, the open controls), the
// outline and the card's content; and the executor icons the generic graph draws for it.
import { base, markStyles } from '@contraagent/elements/styles';
import { css } from 'lit';
import { executorIconStyles } from '../../../words/executor.js';

export const graphStyles = [
  base,
  executorIconStyles,
  markStyles,
  css`
    /* A column: a height set on the host is the graph's, less the lines above it. */
    :host { display: flex; flex-direction: column; }
    cae-layered-graph { flex: auto; min-height: 0; }

    /* The toolbar's start: the outline's control, where the layer is, the pinned unit, then the open controls. Each is an item of
       the toolbar itself, so the open controls and the view switch stay together at its end and wrap together onto a line of their own. */
    .tbar { display: contents; }
    .tbar > nav { flex: 1 1 auto; min-width: 0; }
    .otog { all: unset; box-sizing: border-box; display: grid; place-items: center; width: 26px; height: 26px; margin-inline-start: -4px; cursor: pointer;
      color: var(--text-2); border-radius: var(--radius-md); }
    .otog:hover { color: var(--text); background: var(--raise); }
    .otog[aria-expanded='true'] { color: var(--text); background: var(--raise); }
    .otog:focus-visible { outline: var(--focus-width) solid var(--focus); outline-offset: 1px; }
    .crumbs { display: flex; flex-wrap: wrap; align-items: center; gap: 2px 6px; list-style: none; margin: 0; padding: 0; min-width: 0; font-size: var(--font-size-sm); }
    .crumbs li { display: inline-flex; align-items: center; gap: 6px; min-width: 0; }
    .crumbs .sep { color: var(--text-muted); }
    .crumbs button { all: unset; cursor: pointer; color: var(--text-2); overflow-wrap: anywhere; }
    .crumbs .fn { font-family: var(--mono); }
    .crumbs button:hover { color: var(--text); text-decoration: underline; }
    .crumbs button:focus-visible { outline: var(--focus-width) solid var(--focus); outline-offset: 2px; border-radius: var(--radius-sm); }
    .crumbs [aria-current] { color: var(--text); font-weight: 600; overflow-wrap: anywhere; }
    .pin { display: inline-flex; align-items: center; gap: 8px; color: var(--text-2); }
    .opens { display: inline-flex; margin-inline-start: auto; border: 1px solid var(--line); border-radius: var(--radius-md); overflow: hidden; }
    .opens button { all: unset; cursor: pointer; padding: 0 9px; line-height: 24px; font-size: var(--font-size-xs); color: var(--text-2); white-space: nowrap; }
    .opens button + button { border-inline-start: 1px solid var(--line); }
    .opens button:hover { color: var(--text); background: var(--raise); }
    .opens button:focus-visible { outline: var(--focus-width) solid var(--focus); outline-offset: -2px; }
    .opens button[aria-pressed='true'] { color: var(--text); background: var(--accent-bg); }
    @media (forced-colors: active) {
      .opens button[aria-pressed='true'] { outline: 2px solid Highlight; outline-offset: -2px; }
      .otog[aria-expanded='true'] { outline: 1px solid CanvasText; }
    }

    /* The lines above the canvas: a missing layer, the forecast, the tasks no flow awaited, the arrival orders. */
    .missing { margin-bottom: 8px; font-size: var(--font-size-xs); color: var(--status-attention); }
    .missing code { font-family: var(--mono); }

    /* The card's content: laid out by the card itself. */
    .card { display: contents; }
    .ic { display: block; flex: none; }
    .loop-ic { color: var(--text-2); }
    .in-ic { color: var(--text-muted); }
    .card h4 { margin: 0; display: flex; align-items: center; gap: 8px; font-family: var(--mono); font-size: var(--font-size-sm); font-weight: 600;
      color: var(--text); overflow-wrap: anywhere; }
    .card h4 .mark { --m: 10px; display: inline-block; cursor: default; animation: none; }
    .card h4 .mark:hover { outline: none; }
    .card h4 .k-ic { width: 18px; height: 18px; margin: 0; border-radius: var(--radius-sm); font-size: 10px; }
    .card .sub { color: var(--text-2); margin-top: -4px; }
    .card dl { display: grid; grid-template-columns: fit-content(42%) minmax(0, 1fr); gap: 3px 12px; margin: 0; line-height: 1.45; }
    .card dt { color: var(--text-muted); word-break: keep-all; overflow-wrap: break-word; }
    .card dd { margin: 0; color: var(--text); overflow-wrap: anywhere; font-variant-numeric: tabular-nums; }
    /* A value that names itself: across the card. */
    .card dd.lead { grid-column: 1 / -1; }
    .card dd .cause { color: var(--text-2); }
    .card dd .err { color: var(--status-failed); }
    .card dd .warn { color: var(--status-attention); }
    .card .acts { display: flex; flex-wrap: wrap; align-items: center; gap: 6px 14px; padding-top: 8px; border-top: 1px solid var(--line); }
    .card .go { all: unset; cursor: pointer; color: var(--accent); overflow-wrap: anywhere; }
    .card .go.primary { font-weight: 600; }
    .card .go:hover { text-decoration: underline; }
    .card .go:focus-visible { outline: var(--focus-width) solid var(--focus); outline-offset: 2px; border-radius: 3px; }
    .card .acts .switch { margin-left: auto; }
    .switch { all: unset; cursor: pointer; font-size: var(--font-size-xs); color: var(--text-2); padding: 2px 8px; border-radius: var(--radius-md); border: 1px solid var(--line); }
    .switch:hover { color: var(--text); border-color: var(--line2); }
    .switch:focus-visible { outline: var(--focus-width) solid var(--focus); outline-offset: 1px; }
    .forecast { font-size: var(--font-size-xs); color: var(--text-muted); margin: 0 0 8px; display: flex; flex-wrap: wrap; align-items: center; gap: 4px; }
    .forecast .expected-mark { display: inline-block; width: 18px; height: 10px; border: 1.5px dotted var(--line2); border-radius: var(--radius-pill); margin-right: 4px; }
    .unawaited { display: flex; flex-wrap: wrap; align-items: center; gap: 6px; margin: 0 0 8px; }
    .card .down { display: flex; flex-wrap: wrap; gap: 6px; margin-top: 4px; }
    .card .wide { grid-column: 1 / -1; }
    /* An arrival order: a line an item (its place, its task's name, its emitted row or its result), a divider where a
       resume chose anew, and the count of the items past the first twelve, which opens them. */
    .arrived, .arrived ol { list-style: none; margin: 0; padding: 0; }
    .arrived .ar { display: grid; grid-template-columns: 2em minmax(0, 1fr) auto; column-gap: 8px; align-items: baseline; line-height: 1.35; }
    .arrived .n { text-align: right; color: var(--text-muted); font-variant-numeric: tabular-nums; }
    .arrived .who { min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
    .arrived .who .taskchip { padding: 0; border: 0; background: none; line-height: inherit; color: var(--text); }
    .arrived .who .taskchip:hover { color: var(--accent); text-decoration: underline; }
    .arrived .what { white-space: nowrap; color: var(--text-2); }
    .arrived .more summary { margin-left: calc(2em + 8px); line-height: 1.35; color: var(--text-muted); cursor: pointer; }
    .arrived .anew { display: flex; align-items: center; gap: 8px; margin: 3px 0 1px; line-height: 1.35; color: var(--text-2); }
    .arrived .anew::after { content: ''; flex: 1; border-top: 1px solid var(--line2); }
    .arrivals { display: grid; grid-template-columns: fit-content(30%) minmax(0, 1fr); gap: 4px 12px; margin: 0 0 8px; }

    /* The outline: the canvas's column beside the frame (above it on a narrow screen), which scrolls it. */
    .outline { font-size: var(--font-size-xs); padding: 6px 6px 8px 4px; }
    .otree, .otree ul { list-style: none; margin: 0; padding: 0; }
    .otree ul { padding-left: 10px; }
    .orow { display: grid; grid-template-columns: 16px minmax(0, 1fr); align-items: start; border-radius: var(--radius-md); }
    .orow.sel { background: var(--accent-bg); }
    .orow.cur .ol { font-weight: 600; color: var(--text); }
    .odisc { all: unset; cursor: pointer; width: 16px; text-align: center; color: var(--text-muted); font-size: 10px; line-height: 22px; }
    .odisc:focus-visible, .oname:focus-visible { outline: var(--focus-width) solid var(--focus); outline-offset: 1px; border-radius: var(--radius-sm); }
    .oname { all: unset; cursor: pointer; display: flex; align-items: flex-start; gap: 6px; min-width: 0; padding: 3px 6px 3px 2px; border-radius: var(--radius-md); color: var(--text-2); }
    .oname:hover { background: var(--raise); color: var(--text); }
    .oname .loop-ic { flex: none; color: var(--text-muted); }
    .ol { flex: 1; min-width: 0; overflow-wrap: break-word; line-height: 1.35; }
    .ol.fn { font-family: var(--mono); }
    .ocount { flex: none; font-size: var(--font-size-xs); color: var(--text-muted); font-variant-numeric: tabular-nums; }
    .onote { grid-column: 2; display: flex; flex-wrap: wrap; gap: 0 8px; padding: 0 6px 2px 2px; font-size: var(--font-size-xs); }
    .onote .err { color: var(--status-failed); }
    .onote .warn { color: var(--status-attention); }
    .onote .live { color: var(--status-running); }
    .onote .mut { color: var(--text-muted); }
  `,
];

/** The executor icons as the generic graph draws them: in a node's name, the legend, the table and a loop's passes. */
export const iconStyles = [
  executorIconStyles,
  css`
    .node .k-ic { width: 16px; height: 16px; margin-right: 6px; border-radius: var(--radius-sm); font-size: 9.5px; }
    .legend .k-ic { width: 14px; height: 14px; margin: 0; border-radius: var(--radius-sm); font-size: 8.5px; }
    .list .k-ic { width: 16px; height: 16px; border-radius: var(--radius-sm); font-size: 9.5px; }
    .list .nm .k-ic { margin: 0 -2px 0 0; }
    .matrix thead th.nh .k-ic { width: 14px; height: 14px; margin-right: 5px; border-radius: var(--radius-sm); font-size: 8.5px; vertical-align: -2px; }
  `,
];
