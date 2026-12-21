import {
  deriveRun,
  elapsedS,
  isPython,
  isRunLive,
  isRunPanel,
  typedBody,
  type TypedPanelBody,
  liveActivities,
  runAccounts,
  runRelative,
  spendOf,
  type MonitorClient,
  type Problem,
  type Info,
  type RunState,
  type HostSummary,
  type RunSummary,
  type TaskOutcome,
  type TaskRow,
  type CredentialRest,
} from '@contraagent/api';
import { awaitedQuestion } from '../../adapters/asks.js';
import { localized, msg, str } from '@lit/localize';
import { LitElement, css, html, nothing, type PropertyValues, type TemplateResult } from 'lit';
import { customElement, property, query, state } from 'lit/decorators.js';
import { guard } from 'lit/directives/guard.js';
import { repeat } from 'lit/directives/repeat.js';
import { emit } from '../../core/events.js';
import { getLocale } from '../../core/i18n.js';
import type { OverviewChart } from '../../core/view-route.js';
import { facts, fmtDur, kindUnit, sentence } from '../../words/format.js';
import { costWords } from '../../words/cost.js';
import { notStartedCause, outcomeLabel, questionNumber, restParts, stopLabel } from '../../words/index.js';
import { runLimitLine } from '../../adapters/kpi-tiles.js';
import { applyTranscriptEvents, emptyTranscript } from '../../adapters/transcript/index.js';
import { stoppedAt } from '../../words/flow-calls.js';
import { starts } from '@contraagent/elements';
import { base } from '@contraagent/elements/styles';
import { factLine, pill, statusWord } from '@contraagent/elements/primitives';
import { outcomeTone } from '../../lib/tone.js';
import { contractStatusLabel } from '../../words/contract.js';
import { codeStrings } from '../../words/panels.js';
import { taskChip } from '../shared/task-chip.js';
import '@contraagent/elements/code/define';
import '@contraagent/elements/count/define';
import '@contraagent/elements/segmented/define';
import '../lists/ca-proc-tree.js';
import './ca-spend-breakdown.js';
import './ca-model-usage.js';
import { standing } from './ca-quota.js';
import './ca-services.js';
import './ca-pipeline-graph.js';
import './ca-run-driver.js';
import './ca-waterfall.js';
import { doneNotes, type CaWaterfall, type ProblemMark } from './ca-waterfall.js';
import { waterfall } from '../../adapters/waterfall.js';

/** The problems of each group listed (failed, not started, partly done); the rest are in the history. */
const PROBLEMS_SHOWN = 5;
/** The later tasks a failure stopped, shown as chips in its case. */
const STOPPED_SHOWN = 4;
/** The lines of a transcript's last message shown in a failure's case. */
const EXCERPT_LINES = 8;
/** The widest overview of a phone, px, as the styles' narrow container query has it. */
const NARROW_PX = 600;

/** What a failure's case quotes: the source of a Python task's function, or the end of an agent task's transcript. */
type Excerpt =
  | { kind: 'source'; code: string; start: number; path: string; mark: number | null }
  | { kind: 'transcript'; text: string }
  | { kind: 'none' };

/** Where a Python task's last try raised: its function's file and line (journal `raised`); null for none. */
function raisedAt(t: TaskOutcome): { file: string; line: number } | null {
  const last = t.tries[t.tries.length - 1] ?? t.attempts[t.attempts.length - 1];
  const r = last?.raised;
  return r?.file && typeof r.line === 'number' ? { file: r.file, line: r.line } : null;
}

/** One problem as the list numbers it: the task, its group's word and tone, and, for a failure, the tasks it stopped. */
interface Listed {
  /** Its number, 0 when the problems need none. */
  n: number;
  task: TaskOutcome;
  tone: 'failed' | 'attention';
  stopped: TaskOutcome[];
}

/** A typed body in one line: its title, else its first tile's label and value; '' when it has neither. */
function typedPeek(b: TypedPanelBody): string {
  if (b.title) return b.title;
  if (b.type === 'tiles') {
    const t = b.tiles[0];
    return t ? `${t.label}: ${String(t.value)}` : '';
  }
  if (b.type === 'blocks') {
    for (const block of b.blocks) {
      const inner = typedBody(block);
      const line = inner ? typedPeek(inner) : '';
      if (line) return line;
    }
  }
  return '';
}

/** A one-line peek at a panel's body: a typed body by what it says, any other object by its keys. */
function peek(v: unknown): string {
  if (v === undefined) return msg('Loading…');
  const typed = typedBody(v);
  if (typed) return typedPeek(typed);
  if (v === null || typeof v !== 'object') return JSON.stringify(v);
  const keys = Object.keys(v);
  if (!keys.length) return msg('none', { id: 'none', desc: 'An empty value' });
  const names = `${keys.slice(0, 4).join(', ')}${keys.length > 4 ? ', …' : ''}`;
  return Array.isArray(v) ? msg(str`${keys.length} items: ${names}`) : msg(str`${keys.length} keys: ${names}`);
}

/** The tasks that wait for the answer to a question, in plan order. */
const asking = (rows: readonly TaskRow[]): TaskRow[] => rows.filter((t) => t.outcome === 'asked');

/** A word of a command line as a shell reads it: quoted when it holds anything but plain characters. */
const shellWord = (w: string): string => (/^[\w@%+=:,./-]+$/.test(w) ? w : `'${w.replaceAll("'", `'\\''`)}'`);

/** The last thing an agent said in a transcript, or the last error it got: its last lines; '' for none. */
function lastWords(rounds: ReturnType<typeof emptyTranscript>['rounds']): string {
  for (let r = rounds.length - 1; r >= 0; r--) {
    const items = rounds[r]!.items;
    for (let i = items.length - 1; i >= 0; i--) {
      const it = items[i]!;
      const text = it.type === 'message' ? it.text : it.type === 'event' ? facts(it.title, it.text) : '';
      if (text.trim()) return text.trim().split('\n').slice(-EXCERPT_LINES).join('\n');
    }
  }
  return '';
}

/**
 * The run on one page, in the order a reader checks it: one strip of the run's
 * state and its command line, then its figures (how far, how long, what it
 * cost, how many run at once); while an identity is paused, a line of its rest;
 * the problems, one line each and numbered, the tasks that wait for an answer
 * first with the question each waits on, the first failure open as its case
 * (its cause, what it stopped, the source or the transcript's last words, where
 * to go next), the tasks that recovered in one line; then every task on one
 * time axis (`<ca-waterfall>`), the problems' numbers on their rows and the
 * task open beside the overview (`taskKey`) marked, or the pipeline graph in
 * its place (`chart`); then where the tokens, the cost and the subscription
 * went, the process tree (while running), the resume cursor and the pipeline's
 * own panels. With `client`, a failure's case quotes the task's source or its
 * transcript.
 *
 * @fires ca-navigate - `{tab, stop?}`: a link to another tab or a panel; `{chart}`: the timeline or the pipeline graph was chosen; `{layer, unit, sel}`: a layer of the pipeline graph, or what is selected in it
 * @fires ca-open-task - `{key, view?}`: a task with a problem (one that waits for an answer: its questions, `life`), or the task that started a service, was clicked
 */
@customElement('ca-overview')
@localized()
export class CaOverview extends LitElement {
  static override styles = [
    base,
    css`
      /* --gut: the room between a strip's edge and its text, the view's (12px on a phone's) */
      :host { display: block; container-type: inline-size; --gut: var(--view-x, 16px); }
      /* A ledger: strips from the overview's one edge to the other, on one surface, a line under each and none at their sides. */
      .ov { display: flex; flex-direction: column; }
      .ov > * { background: var(--panel); border-bottom: 1px solid var(--line); }
      /* the strips of a ledger come in where they stand: a slide would part their lines */
      .ov > .enter { animation-name: settle; }
      @keyframes settle { from { opacity: 0; } }
      /* The head: one strip of cells with a line between them, the run's state first, then its figures, each its
         label over its value; on a narrow page the state above the figures, and the figures two to a row, then one. */
      .head { grid-template-columns: minmax(0, 1fr); border: 0; border-bottom: 1px solid var(--line); border-radius: 0; }
      @container (min-width: 760px) { .head { grid-template-columns: fit-content(28rem) minmax(0, 1fr); } }
      .head > .st { display: flex; align-items: center; padding: 14px var(--gut); }
      .head > .figs { display: grid; grid-template-columns: repeat(auto-fit, minmax(min(100%, 8.5rem), 1fr)); gap: 0; margin: 0; padding: 0; }
      /* a figure: room round it, and between two (and after the state) a short line, its ends short of the strip's */
      .fig { position: relative; min-width: 0; padding: 14px 20px; }
      @container (min-width: 760px) {
        .fig::before { content: ''; position: absolute; inset-block: 12px; inset-inline-start: 0; border-inline-start: 1px solid var(--line); }
      }
      /* narrow: the state above the figures, a faint line between them */
      @container (max-width: 759px) {
        .head > .figs { border-top: 1px solid var(--line-faint); }
        .fig { padding: 10px var(--gut); }
      }
      /* a figure's label and its value in the face of figures, its digits as wide as each other */
      .fig dt { font-family: var(--mono); font-size: calc(var(--font-size-xs) * 11 / 12); letter-spacing: 0.03em; line-height: 1.3; color: var(--text-muted);
        white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
      .fig dt a { color: inherit; }
      .fig dt a:hover { color: var(--accent); }
      .fig dd { display: flex; flex-wrap: wrap; align-items: center; gap: 0 10px; min-width: 0; margin: 2px 0 0; color: var(--text-2); }
      .fig .val { display: block; flex: none; max-width: 100%; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; font-family: var(--mono);
        font-variant-numeric: tabular-nums; font-size: var(--font-size-lg); line-height: 1.1; }
      .fig .val b { font-size: var(--font-size-2xl); font-weight: 600; color: var(--text); }
      .fig .val .of { color: var(--text-2); }
      .fig .val.z, .fig .val.z b { color: var(--text-muted); font-weight: 400; }
      /* a value's second facts: beside it, a line each; under it in a cell too narrow for both */
      .fig .subs { flex: 1 1 8rem; display: flex; flex-direction: column; min-width: 0; font-size: var(--font-size-xs); line-height: 1.2; color: var(--text-muted); }
      .fig .sub { overflow-wrap: anywhere; }
      .fig .sub[data-tone] { color: var(--tone); }
      /* the tasks by how each is: a slim bar under the figure, a segment per status, a line apart */
      .pbar { flex: 1 1 100%; display: flex; gap: 1px; height: 4px; margin-top: 8px; border-radius: 2px; overflow: hidden; }
      .pbar i { min-width: 2px; background: var(--track); }
      .pbar i[data-tone='done'] { background: var(--status-done); }
      .pbar i[data-tone='failed'] { background: var(--status-failed); }
      .pbar i[data-tone='attention'] { background: var(--status-attention); }
      .pbar i[data-tone='running'] { background: var(--status-running); }
      /* beside the run's time: a quiet button, its mark and its words in the muted text, a surface under the pointer */
      button.cmd { display: inline-flex; align-items: center; gap: 4px; padding: 2px 6px; border-radius: var(--radius-sm); border: 0; background: none;
        color: var(--text-muted); cursor: pointer; font: inherit; font-size: calc(var(--font-size-xs) * 11 / 12); line-height: 1.35; white-space: nowrap; }
      button.cmd svg { width: 12px; height: 12px; flex: none; }
      button.cmd:hover { background: var(--raise); color: var(--text); }
      @media (pointer: coarse) {
        button.cmd { padding-block: 6px; }
      }
      /* an identity paused: one strip under the head, its mark in the attention colour */
      .rest { display: flex; align-items: baseline; gap: 8px; padding: 6px var(--gut); font-size: var(--font-size-sm); color: var(--text); }
      .rest .mk { color: var(--status-attention); font-weight: 700; flex: none; }
      .rest .words { min-width: 0; }
      .rest .f { color: var(--text-2); }
      .rest .f:first-child { color: var(--text); }
      /* the problems: a line each, open as a case; a number only where the rows need it */
      .probs { display: flex; flex-direction: column; gap: 6px; padding-block: 12px; font-size: var(--font-size-sm); }
      .probs > * { padding-inline: var(--gut); }
      .probs > .prob.open { padding-inline: 0; }
      .pl { display: flex; align-items: baseline; gap: 10px; min-width: 0; }
      button.no { display: inline-grid; place-items: center; min-width: 1.5em; height: 1.5em; padding: 0 3px; border-radius: var(--radius-sm); border: 1px solid var(--tone);
        background: none; color: var(--tone); font-family: var(--mono); font-size: 11px; font-weight: 600; font-variant-numeric: tabular-nums; line-height: 1;
        cursor: pointer; flex: none; align-self: center; }
      button.no:hover { background: var(--tone-bg); }
      button.line { display: flex; align-items: baseline; gap: 10px; min-width: 0; padding: 2px 0; background: none; border: 0; cursor: pointer; text-align: start; color: inherit;
        font: inherit; }
      button.line .nm { font-family: var(--mono); font-size: var(--font-size-xs); color: var(--text); white-space: nowrap; }
      button.line .why { color: var(--text-2); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; min-width: 0; }
      button.line:hover .nm { color: var(--accent); }
      button.line .chev { color: var(--text-muted); display: inline-block; width: 10px; transition: transform 0.15s; flex: none; }
      button.line[aria-expanded='true'] .chev { transform: rotate(90deg); }
      .pl > .at, button.line .at { flex: none; font-family: var(--mono); font-size: var(--font-size-xs); color: var(--text-muted); white-space: nowrap; }
      /* a case: its line, its cause, what it stopped, where to go; beside them on a wide screen, the source around the line it raised on.
         A band of the strip from its one edge to the other, a line above and under it, its leading line in its tone. */
      .case { display: grid; grid-template-columns: minmax(0, 1fr); gap: 8px 24px; padding: 6px var(--gut) 12px; border-block: 1px solid var(--line);
        background: var(--panel2); box-shadow: inset 3px 0 0 var(--tone); }
      /* a case first or last in its strip meets the strip's edge: the strip's line is its line */
      .probs:has(> .prob.open:first-child) { padding-top: 0; }
      .probs:has(> .prob.open:last-child) { padding-bottom: 0; }
      .prob.open:first-child > .case { border-top: 0; }
      .prob.open:last-child > .case { border-bottom: 0; }
      @container (min-width: 900px) { .case.quoted { grid-template-columns: minmax(0, 1fr) minmax(0, 1fr); align-items: start; } }
      .cbody { display: flex; flex-direction: column; gap: 4px; min-width: 0; }
      .case .cause { font-size: var(--font-size-md); color: var(--text); white-space: pre-wrap; overflow-wrap: anywhere; }
      .case .eff { font-size: var(--font-size-xs); color: var(--text-2); overflow-wrap: anywhere; }
      .case .chips { display: inline-flex; flex-wrap: wrap; gap: 4px; vertical-align: middle; }
      .case .acts { display: flex; flex-wrap: wrap; align-items: center; gap: 4px 16px; margin-top: 2px; font-size: var(--font-size-xs); }
      .case blockquote { margin: 6px 0 0; padding: 6px 10px; border: 1px solid var(--line); border-radius: var(--radius-md); background: var(--well);
        font-size: var(--font-size-xs); white-space: pre-wrap; overflow-wrap: anywhere; color: var(--text-2); max-height: 8rem; overflow: auto; }
      /* a task that waits for an answer: its mark pulses while it waits; its question, two lines at most */
      .ask .jstop::before { display: inline-block; animation: asking 1.6s ease-in-out infinite; }
      @keyframes asking { 50% { opacity: 0.25; } }
      .ask .line { display: flex; align-items: baseline; gap: 10px; min-width: 0; flex: 1 1 auto; padding: 2px 0; }
      .ask .q { flex: 1 1 12rem; min-width: 0; color: var(--text-2); overflow-wrap: anywhere; display: -webkit-box; -webkit-box-orient: vertical; -webkit-line-clamp: 2;
        line-clamp: 2; overflow: hidden; }
      .ask .q .qn { color: var(--text); margin-inline-end: 0.3em; white-space: nowrap; }
      .ask .q code { font-size: var(--font-size-xs); }
      .ask a.nm { font-family: var(--mono); font-size: var(--font-size-xs); color: var(--text); white-space: nowrap; }
      .ask .chev { width: 10px; flex: none; }
      .src { margin-top: 6px; min-width: 0; }
      /* its lines only: the file is the case's place, and three lines need no tools */
      .src cae-code { --cae-code-max-height: 16rem; --cae-code-mark: var(--status-failed); }
      .src cae-code::part(header) { display: none; }
      button.more-src { margin-top: 4px; padding: 0; border: 0; background: none; cursor: pointer; font: inherit; font-size: var(--font-size-xs); color: var(--text-muted); }
      button.more-src:hover { color: var(--accent); text-decoration: underline; }
      /* the tasks done after a retry, a correction or a model switch: one quiet line that opens */
      .rec { font-size: var(--font-size-xs); color: var(--text-2); }
      .rec .ok { color: var(--status-done); }
      .rec ul { margin: 2px 0 4px; padding: 0 0 0 30px; list-style: none; display: flex; flex-direction: column; gap: 2px; }
      .rec li { display: flex; flex-wrap: wrap; align-items: baseline; gap: 4px 14px; }
      .rec .nm { font-family: var(--mono); }
      .rec .tag { color: var(--text-muted); }
      .more { font-size: var(--font-size-xs); }
      /* a link reads as text until the pointer is on it: colour is for a status */
      a.lnk { color: var(--text-2); text-decoration: none; }
      a.lnk:hover, a.lnk:focus-visible { color: var(--accent); text-decoration: underline; }
      /* the breakdowns, closed under one heading */
      details.parts-d > summary { cursor: pointer; font-size: var(--font-size-sm); font-weight: 600; color: var(--text-2); padding: 14px var(--gut); }
      details.parts-d > summary:hover { color: var(--accent); }
      /* open: the breakdowns a band of the ledger, from its one edge to the other, a line between two */
      details.parts-d > .band { border-inline: 0; border-bottom: 0; border-radius: 0; }
      details.parts-d > .band > * { padding: 12px var(--gut); }
      /* the tasks: the timeline, or the pipeline graph; the switch heads it */
      .flow { min-width: 0; }
      .flow cae-segmented { --cae-segmented-height: 24px; --cae-segmented-font-size: var(--font-size-xs); --cae-segmented-padding: 0 10px; }
      .flow > cae-segmented { margin-bottom: 8px; }
      .flow:has(> ca-pipeline-graph) { padding: 12px var(--gut) 16px; }
      /* the custom views: a strip of their cards */
      .ov > .views { border: 0; border-bottom: 1px solid var(--line); border-radius: 0; padding: 12px var(--gut) 16px; }
      /* the breakdowns pair up, two to a row of one height; one alone (the last of an odd
         count, or the only one) takes the whole row */
      .band.parts { grid-template-columns: repeat(auto-fit, minmax(min(100%, max(440px, calc((100% - 1px) / 2))), 1fr)); }
      @container (min-width: 896px) {
        .band.parts > :last-child:nth-child(odd) { grid-column: 1 / -1; }
      }
      h3 a.hl { color: inherit; text-decoration: none; }
      h3 a.hl:hover { color: var(--accent); text-decoration: underline; }
      .pcards { display: grid; grid-template-columns: repeat(auto-fill, minmax(min(320px, 100%), 1fr)); gap: 12px; }
      .pcard { display: grid; grid-template-columns: auto minmax(0, 1fr); gap: 4px 12px; align-items: start; padding: 12px 14px; border-radius: var(--radius-lg);
        background: var(--raise); border: 1px solid var(--line); cursor: pointer; transition: border-color 0.15s;
        text-align: left; color: inherit; font: inherit; width: 100%; min-width: 0; }
      .pcard > div { min-width: 0; }
      .pcard .meta { overflow-wrap: anywhere; }
      .pcard:hover { border-color: var(--accent); }
      .pc-ic { width: 34px; height: 34px; display: grid; place-items: center; border-radius: var(--radius-md); background: var(--well); color: var(--text-2); font-size: var(--font-size-lg); }
      .pc-peek { font-family: var(--mono); font-size: var(--font-size-xs); color: var(--text-2); margin-top: 3px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      .pc-go { grid-column: 2; color: var(--accent); font-size: var(--font-size-xs); opacity: 0.8; margin-top: 6px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      .pcard:hover .pc-go { opacity: 1; }
      .cur-units { display: grid; grid-template-columns: repeat(auto-fill, minmax(260px, 1fr)); gap: 8px 14px; }
      .cu { display: grid; grid-template-columns: 90px 1fr 70px auto; gap: 8px; align-items: center; }
      .cu-bar { height: 5px; border-radius: 3px; background: var(--track); overflow: hidden; }
      .cu-bar i { display: block; height: 100%; background: var(--meter); }
      /* a phone: a problem's line wraps under its name */
      @container (max-width: 600px) {
        .pl { flex-wrap: wrap; align-items: start; }
        button.line { flex: 1 1 0; flex-wrap: wrap; row-gap: 0; }
        button.line .why { white-space: normal; flex-basis: 100%; overflow-wrap: anywhere; padding-inline-start: 20px; }
        .pl > button.no { align-self: start; margin-top: 3px; }
        .ask .line { flex: 1 1 0; flex-wrap: wrap; row-gap: 0; }
        .ask .q { flex-basis: 100%; padding-inline-start: 20px; }
        .case :is(.src, blockquote) { display: none; }
      }
      @media (forced-colors: active) {
        .pbar { outline: 1px solid CanvasText; }
        .pbar i[data-tone] { background: CanvasText; }
        .case { box-shadow: none; border-inline-start: 3px solid CanvasText; }
      }
    `,
  ];

  @property({ attribute: false }) state!: RunState;
  @property({ attribute: false }) summary: RunSummary | undefined;
  /** The run's host (a hub). */
  @property({ attribute: false }) host: HostSummary | undefined;
  @property({ attribute: false }) info!: Info;
  /** Where a failure's case reads the task's source or transcript; without it, the case quotes neither. */
  @property({ attribute: false }) client: MonitorClient | null = null;
  @property() run = '';
  /** What draws the run's tasks: the timeline or the pipeline graph (`ViewRoute.chart`). */
  @property() chart: OverviewChart = 'timeline';
  /** The pipeline graph's layer (`ViewRoute.layer`). */
  @property() layer = '';
  /** The unit highlighted in the pipeline graph (`ViewRoute.unit`). */
  @property() unit = '';
  /** What is selected in the pipeline graph (`ViewRoute.sel`). */
  @property() sel = '';
  /** The task open beside the overview, by key: its row in the timeline is marked; null for none. */
  @property({ attribute: false }) taskKey: string | null = null;

  /** The problems whose case the reader opened or closed, by key: true open. The first failure is open until closed. */
  @state() private cases = new Map<string, boolean>();
  /** What each case quotes, by task key, once read. */
  @state() private excerpts = new Map<string, Excerpt>();
  /** The command line's button after a click: copied, or not. */
  @state() private copied: '' | 'ok' | 'no' = '';
  @query('ca-waterfall') private waterfall?: CaWaterfall | null;

  private reading = new Set<string>();

  /** A phone's width: the first failure's case is closed until opened, so the timeline starts on the first screen. */
  @state() private narrow = false;
  /** The tasks done after a retry, a correction or a model switch: their line is open. */
  @state() private recOpen = false;
  /** The problems whose source is shown whole, not only the lines around the line it raised on. */
  @state() private fullSource = new Set<string>();
  private readonly resized =
    typeof ResizeObserver === 'undefined' ? null : new ResizeObserver(([e]) => (this.narrow = (e?.contentRect.width ?? 1000) <= NARROW_PX));

  override connectedCallback(): void {
    super.connectedCallback();
    this.resized?.observe(this);
  }

  override disconnectedCallback(): void {
    super.disconnectedCallback();
    this.resized?.disconnect();
  }

  protected override updated(changed: PropertyValues<this>): void {
    if (changed.has('run') && changed.get('run') !== undefined) {
      this.cases = new Map();
      this.excerpts = new Map();
    }
    // A case that is open quotes its task once read.
    for (const p of this.listed()) if (this.isOpen(p)) void this.read(p.task);
  }

  private go(tab: 'outputs' | 'procs' | 'journal' | `panel:${string}`, stop?: string): void {
    emit(this, 'ca-navigate', { tab, ...(stop ? { stop } : {}) });
  }

  /** Open a task: a Python task has no transcript, so its output. */
  private open(t: { key: string; executor?: string }): void {
    emit(this, 'ca-open-task', { key: t.key, ...(isPython(t) ? { view: 'output' as const } : {}) });
  }

  /** A link's click: no navigation of the page's own, then `go`. */
  private nav(e: Event, go: () => void): void {
    e.preventDefault();
    go();
  }

  override render() {
    const s = this.state;
    const live = isRunLive(s, this.summary);
    // A run's own views: a trends panel is computed over a period, not for this run (the Trends page).
    const panels = this.info.panels.filter(isRunPanel);
    const listed = this.listed();
    const parts = this.parts(live);
    return html`<div class="ov">
      ${this.head(live)}
      ${this.restLine(live)}
      ${this.problemList(listed)}
      <section class="flow enter">
        <h3 class="sr">${this.chart === 'graph' ? msg('Pipeline') : msg('Timeline')}</h3>
        ${this.chart === 'graph' ? this.switch() : nothing}
        ${
          this.chart === 'graph'
            ? html`<ca-pipeline-graph .plan=${s.plan} .forecast=${s.forecast} .journal=${s.journal} .run=${this.run} .layer=${this.layer} .unit=${this.unit} .sel=${this.sel} ?live=${live}></ca-pipeline-graph>`
            : html`<ca-waterfall .journal=${s.journal} .plan=${s.plan} .procs=${s.procs} ?live=${live} .run=${this.run} .taskKey=${this.taskKey}
                .marks=${new Map<string, ProblemMark>(listed.map((p) => [p.task.key, { n: p.n, tone: p.tone }]))}>${this.switch('corner')}</ca-waterfall>`
        }
      </section>
      ${
        parts.length
          ? html`<details class="parts-d enter"><summary>${msg('Breakdowns')}</summary><div class="hairline-grid band parts">${parts}</div></details>`
          : nothing
      }
      ${
        panels.length
          ? html`<section class="panel enter views">
            <h3 title=${msg('monitor.Panel')}>${msg('Custom views')}</h3>
            ${this.panelCards(panels)}
          </section>`
          : nothing
      }
    </div>`;
  }

  /** The switch between the timeline and the pipeline graph. */
  private switch(slot?: string) {
    return html`<cae-segmented slot=${slot ?? nothing} label=${msg('Tasks drawn as')} .value=${this.chart}
      .options=${[
        { value: 'timeline', label: msg('Timeline') },
        { value: 'graph', label: msg('Graph') },
      ]}
      @cae-change=${(e: CustomEvent<{ value: string }>) => emit(this, 'ca-navigate', { chart: e.detail.value === 'graph' ? 'graph' : 'timeline' })}></cae-segmented>`;
  }

  // ---- the head: the run's state, its figures by what they answer, its command line ----

  private head(live: boolean) {
    const s = this.state;
    const argv = s.procs?.argv ?? [];
    return html`<section class="head hairline-grid enter">
      <div class="st">
        <h3 class="sr">${msg('Run')}</h3>
        <ca-run-driver compact .procs=${s.procs} .summary=${this.summary} .plan=${s.plan} .host=${this.host}>${argv.length ? this.copyButton(argv) : nothing}</ca-run-driver>
      </div>
      <dl class="figs">${this.progressFig()}${this.timeFig(live)}${this.costFig()}${live ? this.slotsFig() : nothing}</dl>
    </section>`;
  }

  /** How far the run is: its finished tasks of all, and a bar of every task by how it is. */
  private progressFig() {
    const c = deriveRun(this.state.journal, this.state.plan).counts;
    const seg: [number, string][] = [
      [c.done + c.recovered + c.skipped + c.cancelled, 'done'],
      [c.partial + c.not_started + c.asked, 'attention'],
      [c.failed, 'failed'],
      [c.running, 'running'],
      [c.waiting, ''],
    ];
    return html`<div class="fig">
      <dt>${msg('Progress')}</dt>
      <dd><span class="val num"><b>${c.finished}</b><span class="of">/${c.total}</span></span>
        <span class="pbar" role="img" aria-label=${msg(str`${c.finished} of ${c.total} tasks done`)}>${seg
          .filter(([n]) => n)
          .map(([n, tone]) => html`<i style="flex:${n}" data-tone=${tone || nothing}></i>`)}</span></dd>
    </div>`;
  }

  /** How long the run took, or has run so far. */
  private timeFig(live: boolean) {
    const p = this.state.procs;
    const started = Date.parse(p?.started_at ?? '');
    if (live && !Number.isNaN(started)) {
      return html`<div class="fig"><dt>${msg('Time')}</dt><dd><span class="val num"><b><cae-elapsed .since=${starts.at(`ov:${p?.pid ?? ''}`, (Date.now() - started) / 1000)}></cae-elapsed></b></span></dd></div>`;
    }
    const took = this.summary ? elapsedS(this.summary) : null;
    return took == null
      ? nothing
      : html`<div class="fig"><dt>${msg('Time')}</dt><dd><span class="val num"><b>${fmtDur(took)}</b></span></dd></div>`;
  }

  /** What the run cost; beside it, the agent sessions that reported none, and what it spent of its run cost limit. */
  private costFig() {
    const sp = spendOf(this.state.journal);
    const limit = this.state.plan.run_spend;
    if (!sp && !limit) return nothing;
    const w = costWords(sp?.cost ?? 0, sp?.unknown ?? 0);
    return html`<div class="fig">
      <dt>${msg('Cost')}</dt>
      <dd><span class="val num ${sp?.cost ? '' : 'z'}" title=${w.tip || nothing}><b>${w.value}</b></span>
        ${
          w.rest || limit
            ? html`<span class="subs">${w.rest ? html`<span class="sub num">${w.rest}</span>` : nothing}${
                limit
                  ? html`<span class="sub num" data-tone=${limit.spent_usd >= limit.max_run_spend_usd ? 'attention' : nothing}>${runLimitLine(limit)}</span>`
                  : nothing
              }</span>`
            : nothing
        }</dd>
    </div>`;
  }

  /** While the run lives: the tasks running now of the most it runs at once. */
  private slotsFig() {
    const busy = liveActivities(this.state.procs).length;
    const max = this.state.procs?.max_workers || 0;
    return html`<div class="fig">
      <dt title=${msg('Limit: max_concurrent')}>${msg('Running at once')}</dt>
      <dd><span class="val num ${busy ? '' : 'z'}"><b>${busy}</b>${max ? html`<span class="of">/${max}</span>` : nothing}</span></dd>
    </div>`;
  }

  /**
   * While an identity is paused: one line of its rest under the head, `Identity personal paused  5-hour usage 93%
   * limit 90%  until 10/14 14:30`; the breakdowns hold the rests that ended. Nothing while none is paused.
   */
  private restLine(live: boolean) {
    const now = this.pausedNow(live);
    if (!now.length) return nothing;
    return html`${now.map(
      (r) => html`<div class="rest enter" role="status"><span class="mk" aria-hidden="true">◌</span>
        <span class="words">${factLine(restParts(r))}</span></div>`,
    )}`;
  }

  /** The rests that stand now (`standing`), one per identity. */
  private pausedNow(live: boolean): CredentialRest[] {
    const at = Date.now();
    const seen = new Set<string>();
    return (this.state.plan.rests ?? []).filter((r) => standing(r, live, at) && !seen.has(r.credential) && !!seen.add(r.credential));
  }

  private copyButton(argv: readonly string[]) {
    const copy = async () => {
      try {
        await navigator.clipboard.writeText(argv.map(shellWord).join(' '));
        this.copied = 'ok';
      } catch {
        this.copied = 'no';
      }
      setTimeout(() => (this.copied = ''), 2000);
    };
    return html`<button type="button" class="cmd" title=${argv.join(' ')} @click=${copy}>
      <svg viewBox="0 0 12 12" aria-hidden="true" focusable="false"><g fill="none" stroke="currentColor" stroke-width="1.2"><rect x="3.5" y="3.5" width="7" height="7" rx="1" /><path d="M8.5 1.5h-6a1 1 0 0 0-1 1v6" /></g></svg
      >${this.copied === 'ok' ? msg('Copied') : this.copied === 'no' ? msg('Not copied') : msg('Copy command line')}</button>`;
  }

  // ---- the problems ----

  /**
   * The problems, numbered: the tasks that wait for an answer, the failed tasks, then those not started for a reason
   * of their own, then the partly done; the first few of each.
   */
  private listed(): Listed[] {
    const d = deriveRun(this.state.journal, this.state.plan);
    const { failed, notStarted, partial } = d.problems;
    const out: Listed[] = [];
    const add = (task: TaskOutcome, tone: Listed['tone'], stopped: TaskOutcome[] = []) =>
      out.push({ n: out.length + 1, task, tone, stopped });
    asking(d.rows)
      .slice(0, PROBLEMS_SHOWN)
      .forEach((t) => add(t, 'attention'));
    failed.slice(0, PROBLEMS_SHOWN).forEach((p: Problem) => add(p.task, 'failed', p.stopped));
    notStarted.slice(0, PROBLEMS_SHOWN).forEach((t) => add(t, 'attention'));
    partial.slice(0, PROBLEMS_SHOWN).forEach((t) => add(t, 'attention'));
    // A number only where the reader needs it to find a problem's row: more than two, or two that ended alike.
    const numbered = out.length > 2 || new Set(out.map((p) => p.task.outcome)).size < out.length;
    return numbered ? out : out.map((p) => ({ ...p, n: 0 }));
  }

  /** A problem's case is open: as the reader left it, else open for the first failure only, on a screen wider than a phone's. */
  private isOpen(p: Listed): boolean {
    if (p.task.outcome === 'asked') return false;
    const first = this.listed().find((l) => l.task.outcome === 'failed');
    return this.cases.get(p.task.key) ?? (p.task.outcome === 'failed' && first?.task.key === p.task.key && !this.narrow);
  }

  private problemList(listed: Listed[]) {
    const d = deriveRun(this.state.journal, this.state.plan);
    const { failed, notStarted, partial } = d.problems;
    const asked = asking(d.rows).length;
    const rec = this.recoveredLine();
    if (!listed.length && rec === nothing) return nothing;
    return html`<section class="probs enter" aria-label=${msg('Problems')}>
      ${repeat(
        listed,
        (p) => p.task.key,
        (p) => (p.task.outcome === 'asked' ? this.askedLine(p) : this.problem(p)),
      )}
      ${
        asked > PROBLEMS_SHOWN
          ? html`<div class="more meta">${asked - PROBLEMS_SHOWN === 1 ? msg('1 more waiting for an answer') : msg(str`${asked - PROBLEMS_SHOWN} more waiting for an answer`)}</div>`
          : nothing
      }
      ${this.moreInHistory(failed.length, 'bad')}${this.moreInHistory(notStarted.length, 'invalid_input')}${this.moreInHistory(partial.length, 'partial')}
      ${rec}
    </section>`;
  }

  /**
   * A problem: closed, one line (its number when the reader needs it to find its row, how it ended,
   * its name, its cause); open, its case, whose head is that line without the cause, which the case says.
   */
  private problem(p: Listed) {
    const t = p.task;
    const open = this.isOpen(p);
    const cause = this.cause(t);
    const toggle = () => (this.cases = new Map(this.cases).set(t.key, !open));
    const at = raisedAt(t);
    const place = at
      ? html`<span class="at" title=${runRelative(at.file, this.run)}>${at.file.slice(at.file.lastIndexOf('/') + 1)}:${at.line}</span>`
      : nothing;
    const no = this.number(p);
    const line = html`<button type="button" class="line" aria-expanded=${open ? 'true' : 'false'} @click=${toggle}>
        <span class="chev" aria-hidden="true">›</span>
        ${statusWord({ text: outcomeLabel(t.outcome), tone: outcomeTone(t.outcome) })}
        <span class="nm">${kindUnit(t)}</span>
        ${open ? nothing : html`<span class="why" title=${cause}>${cause}${this.narrow ? html` ${place}` : nothing}</span>`}
      </button>`;
    if (!open) return html`<div class="prob"><div class="pl">${no}${line}${this.narrow ? nothing : place}</div></div>`;
    return html`<div class="prob open">${this.caseOf(p, cause, html`<div class="pl">${no}${line}${place}</div>`)}</div>`;
  }

  /** A problem's number, a button to its row in the timeline; nothing where the problems need no number. */
  private number(p: Listed) {
    return p.n
      ? html`<button type="button" class="no" data-tone=${p.tone} title=${msg('Show in timeline')} aria-label=${msg(str`Problem ${p.n}: show in timeline`)}
          @click=${() => this.toRow(p.task.key)}>${p.n}</button>`
      : nothing;
  }

  /**
   * A task that waits for the answer to a question, first of the problems: its status, its mark pulsing while it
   * waits, its name (to its questions), and the question it waits on, `Question #2` and its JSON in two lines at most,
   * the whole in its tooltip.
   */
  private askedLine(p: Listed) {
    const t = p.task;
    const q = awaitedQuestion(this.state.asks[t.key] ?? []);
    return html`<div class="prob ask"><div class="pl">${this.number(p)}<span class="line"><span class="chev" aria-hidden="true"></span>
      ${statusWord({ text: outcomeLabel('asked'), tone: 'attention' })}
      <a class="lnk nm" href="#" @click=${(e: Event) => this.nav(e, () => emit(this, 'ca-open-task', { key: t.key, view: 'life' }))}>${kindUnit(t)}</a>
      ${
        q
          ? html`<span class="q" title=${JSON.stringify(q.question, null, 2)}><span class="qn">${questionNumber(q.number + 1)}</span> <code>${JSON.stringify(q.question)}</code></span>`
          : nothing
      }
    </span></div></div>`;
  }

  /** A problem's case: its line, then its cause, what it stopped and where to go, in three lines; beside them the source around the line it raised on, or the transcript's last words. */
  private caseOf(p: Listed, cause: string, head: TemplateResult) {
    const t = p.task;
    const ex = this.excerpts.get(t.key);
    const effect = this.effect(p);
    return html`<div class="case ${ex?.kind === 'source' || ex?.kind === 'transcript' ? 'quoted' : ''}" data-tone=${p.tone}>
      <div class="cbody">
        ${head}
        <div class="cause" data-tone=${p.tone}>${cause}</div>
        ${effect ? html`<div class="eff">${effect.text}${effect.chips ?? nothing}</div>` : nothing}
        <div class="acts">
          <a class="lnk" href="#" @click=${(e: Event) => this.nav(e, () => this.open(t))}>${msg('Task detail')}</a>
          ${t.outcome === 'failed' ? html`<a class="lnk" href="#" @click=${(e: Event) => this.nav(e, () => this.go('journal', 'bad'))}>${msg('Failed attempts in history')}</a>` : nothing}
        </div>
      </div>
      ${this.quote(t.key, ex)}
    </div>`;
  }

  /** What a case quotes: the three lines of the source around the line it raised on (a control shows them all), or the transcript's last words. */
  private quote(key: string, ex: Excerpt | undefined) {
    if (ex?.kind === 'transcript') return html`<blockquote title=${msg('Last message of the transcript')}>${ex.text}</blockquote>`;
    if (ex?.kind !== 'source') return nothing;
    const lines = ex.code.split('\n');
    const all = this.fullSource.has(key) || lines.length <= 3;
    const from = all ? 0 : Math.max(0, Math.min(lines.length - 3, (ex.mark ?? ex.start + 1) - ex.start - 1));
    const shown = all ? lines : lines.slice(from, from + 3);
    const toggle = () => {
      const next = new Set(this.fullSource);
      if (!next.delete(key)) next.add(key);
      this.fullSource = next;
    };
    return html`<div class="src">
      <cae-code wrap .code=${shown.join('\n')} language="python" .start=${ex.start + from} .highlight=${ex.mark === null ? [] : [ex.mark]} label=${ex.path}
        .maxLines=${400} .strings=${codeStrings()}></cae-code>
      ${
        lines.length > 3
          ? html`<button type="button" class="more-src" aria-expanded=${all ? 'true' : 'false'} @click=${toggle}>${
              all ? msg('Show the lines around it') : msg(str`Show all ${lines.length} lines`)
            }</button>`
          : nothing
      }
    </div>`;
  }

  /** Why a problem is one: a failure's or a partial task's last reason, a task's cause of not starting. */
  private cause(t: TaskOutcome): string {
    if (t.outcome === 'not_started') {
      const c = notStartedCause(t, deriveRun(this.state.journal, this.state.plan).outcomes, this.run);
      if (c) return sentence(c);
    }
    const last = t.attempts[t.attempts.length - 1];
    return runRelative(last?.reason || stopLabel(last?.stop) || '—', this.run);
  }

  /**
   * What a problem did beyond itself, in one line: the flow call it stopped, else the later tasks it
   * kept from starting, else an output it left off its checks; null when none. That a failed task did not
   * write its output goes without saying.
   */
  private effect(p: Listed): { text: string; chips?: TemplateResult } | null {
    const t = p.task;
    const flow = (this.state.plan.flow_calls ?? []).find((f) => f.raised_by === t.key);
    if (flow) return { text: stoppedAt(flow, this.run) };
    if (p.stopped.length) {
      return {
        text: p.stopped.length === 1 ? msg('1 later task not started') : msg(str`${p.stopped.length} later tasks not started`),
        chips: html` <span class="chips">${p.stopped.slice(0, STOPPED_SHOWN).map((x) => taskChip(this, kindUnit(x), x))}${
          p.stopped.length > STOPPED_SHOWN ? html`<span class="meta">${msg(str`${p.stopped.length - STOPPED_SHOWN} more`)}</span>` : nothing
        }</span>`,
      };
    }
    if (t.outcome === 'failed') return null;
    for (const c of this.state.outputs.contracts) {
      const bad = c.key === t.key ? (c.outputs ?? []).find((o) => o.status && o.status !== 'valid') : undefined;
      if (bad?.status) return { text: `${runRelative(bad.path, this.run)}: ${contractStatusLabel(bad.status)}` };
    }
    return null;
  }

  /**
   * The tasks done after failed attempts, corrections or a model switch: one quiet line, which opens
   * a line for each, its name (to its row) and what it took in short words; nothing when none did.
   */
  private recoveredLine() {
    const d = deriveRun(this.state.journal, this.state.plan);
    const wf = waterfall(d.rows, this.state.plan, null, false, Date.now(), (_k, age) => Date.now() - age * 1000);
    const tasks = (wf?.kinds ?? [])
      .flatMap((k) => k.tasks)
      .filter((t) => !t.quiet && (t.task.outcome === 'done' || t.task.outcome === 'recovered'));
    if (!tasks.length) return nothing;
    return html`<div class="rec">
      <button type="button" class="line" aria-expanded=${this.recOpen ? 'true' : 'false'} @click=${() => (this.recOpen = !this.recOpen)}>
        <span class="chev" aria-hidden="true">›</span><span class="ok" aria-hidden="true">✓</span>
        <span>${tasks.length === 1 ? msg('1 task done after a retry, a correction or a model switch') : msg(str`${tasks.length} tasks done after a retry, a correction or a model switch`)}</span>
      </button>
      ${
        this.recOpen
          ? html`<ul>${tasks.map(
              (
                t,
              ) => html`<li><a class="lnk nm" href="#" title=${msg('Show in timeline')} @click=${(e: Event) => this.nav(e, () => void this.toRow(t.task.key))}>${kindUnit(t.task)}</a>
                ${doneNotes(t, this.run).map((n) => html`<span class="tag" title=${n.tip}>${n.text}</span>`)}</li>`,
            )}</ul>`
          : nothing
      }
    </div>`;
  }

  /** A link to the rest of a group in the history filtered to `stop`; nothing when every one is listed. */
  private moreInHistory(all: number, stop: string) {
    if (all <= PROBLEMS_SHOWN) return nothing;
    const n = all - PROBLEMS_SHOWN;
    return html`<div class="more"><a class="lnk" href="#" @click=${(e: Event) => this.nav(e, () => this.go('journal', stop))}>${
      n === 1 ? msg('1 more in history') : msg(str`${n} more in history`)
    }</a></div>`;
  }

  /** A problem's row in the timeline: the timeline shown, then its row. */
  private async toRow(key: string): Promise<void> {
    if (this.chart !== 'timeline') {
      emit(this, 'ca-navigate', { chart: 'timeline' });
      await new Promise((r) => setTimeout(r, 0));
      await this.updateComplete;
    }
    await this.waterfall?.reveal(key);
  }

  /** Reads what a problem's case quotes: a Python task's source, an agent task's last words; once per task. */
  private async read(t: TaskOutcome): Promise<void> {
    const client = this.client;
    if (!client || this.excerpts.has(t.key) || this.reading.has(t.key)) return;
    this.reading.add(t.key);
    let ex: Excerpt = { kind: 'none' };
    try {
      const d = await client.task(this.run, t.key);
      if (isPython(t)) {
        const def = d.definition;
        const src = def?.files?.find((f) => f.part === 'source');
        if (src?.text) {
          const start = def?.line || 1;
          // The line it raised on, when it is a line of the source shown.
          const at = raisedAt(t);
          const inside = at && at.file === (def?.file || src.path) && at.line >= start && at.line < start + src.text.split('\n').length;
          ex = { kind: 'source', code: src.text, start, path: runRelative(def?.file || src.path, this.run), mark: inside ? at.line : null };
        }
      } else if (d.stream) {
        const page = await client.stream(this.run, d.stream);
        const tr = emptyTranscript();
        applyTranscriptEvents(tr, page.events);
        const text = lastWords(tr.rounds);
        if (text) ex = { kind: 'transcript', text };
      }
    } catch {
      // An export holds no transcript, and a task may be gone: the case quotes nothing.
    }
    this.reading.delete(t.key);
    this.excerpts = new Map(this.excerpts).set(t.key, ex);
  }

  /** The breakdowns, each a part of one panel: the process tree (while live), spend, models, subscription, services, resume cursor. */
  private parts(live: boolean) {
    const s = this.state;
    // A rest that stands is the line under the head; the subscription's breakdown holds the others.
    const at = Date.now();
    const rests = (s.plan.rests ?? []).filter((r) => !standing(r, live, at));
    return [
      live
        ? html`<section>
          <h3><a class="hl" href="#" @click=${(e: Event) => this.nav(e, () => this.go('procs'))}>${msg('Process tree')}</a></h3>
          <ca-proc-tree .procs=${s.procs}></ca-proc-tree>
        </section>`
        : null,
      spendOf(s.journal)
        ? html`<section>
          <h3 title=${msg('As the coding agents report them; a session on a subscription costs 0')}>${msg('Tokens and cost by kind')}</h3>
          <ca-spend-breakdown .journal=${s.journal}></ca-spend-breakdown>
        </section>`
        : null,
      s.plan.models?.length
        ? html`<section>
          <h3 title=${msg('What the agent sessions spent on each model, each model of a model switch counted separately (Plan.models)')}>${msg('Models')}</h3>
          <ca-model-usage .models=${s.plan.models}></ca-model-usage>
        </section>`
        : null,
      runAccounts(s.journal).length || rests.length
        ? html`<section>
          <h3 title=${msg('Account-wide, the first and last reading per account, read at each agent session start')}>${msg('Subscription usage')}</h3>
          <ca-quota .journal=${s.journal} .caps=${s.plan.quota_caps ?? []} .rests=${rests} .rule=${s.plan.quota_rule ?? ''} ?live=${live}></ca-quota>
        </section>`
        : null,
      s.plan.services?.length
        ? html`<section>
          <h3 title=${msg('A long-lived helper that the tasks holding one lock share (services.jsonl)')}>${msg('Services')}</h3>
          <ca-services .services=${s.plan.services} .nodes=${s.plan.nodes} ?live=${live}></ca-services>
        </section>`
        : null,
      s.cursor
        ? html`<section>
          <h3 title=${msg('Stage and step per unit (CursorStore)')}>${msg('Resume cursor')}</h3>
          ${guard([s.cursor, getLocale()], () => this.cursor())}
        </section>`
        : null,
    ].filter((p) => p !== null);
  }

  // The run's own position, from its CursorStore: the stage it is in, the stages behind it,
  // and how far each unit has got. Shown only for a run that keeps a cursor (Run.cursor()).
  private cursor() {
    const c = this.state.cursor;
    const units = Object.entries(c?.units ?? {});
    if (!c || (!c.stage && !units.length)) return html`<div class="meta">${msg('No resume cursor')}</div>`;
    const done = c.completed_stages ?? [];
    return html`<div class="chips" style="margin-bottom:10px">
        ${
          done.length || c.stage
            ? html`${done.map((n) => html`<span class="chip" data-tone="done"><span aria-hidden="true">✓</span><span class="sr">${msg('done', { id: 'stage-done', desc: 'A stage of the resume cursor that is complete' })}</span> ${n}</span>`)}${
                c.stage ? html`<span class="chip" data-tone="running"><span class="sr">${msg('current')}</span>${c.stage}</span>` : nothing
              }`
            : html`<span class="meta">${msg('No stage')}</span>`
        }
      </div>
      ${
        units.length
          ? html`<div class="cur-units">
            ${units.map(
              ([u, x]) => html`<div class="cu">
                <span class="jmono">${u}</span>
                <span class="meta">${facts(x.step || '—', x.loop_pass ? msg(str`pass ${x.loop_pass}`) : '')}</span>
                <span class="cu-bar" title=${x.completed.length === 1 ? msg('1 step done') : msg(str`${x.completed.length} steps done`)}><i style="width:${Math.min(100, 12 * (x.completed.length + 1))}%"></i></span>
                ${x.inflight.length ? pill({ text: msg('running'), tone: 'running', title: x.inflight.join('\n') }) : nothing}
              </div>`,
            )}
          </div>`
          : nothing
      }`;
  }

  // One card per view the pipeline added: what it is, a one-line peek, and where to open it.
  private panelCards(panels: Info['panels']) {
    return html`<div class="pcards">
      ${repeat(
        panels,
        (p) => p.name,
        (p) => {
          const line = peek(this.state.panels[p.name]);
          return html`<button type="button" class="pcard" @click=${() => this.go(`panel:${p.name}`)}>
          <span class="pc-ic" aria-hidden="true">${p.icon || '▤'}</span>
          <div>
            <b>${p.title || p.name}</b>
            ${p.description ? html`<div class="meta">${p.description}</div>` : nothing}
            ${line ? html`<div class="pc-peek">${line}</div>` : nothing}
          </div>
          <span class="pc-go">${msg('Show view')}</span>
        </button>`;
        },
      )}
    </div>`;
  }
}

declare global {
  interface HTMLElementTagNameMap {
    'ca-overview': CaOverview;
  }
}
