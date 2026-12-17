import {
  deriveRun,
  isPython,
  isRunLive,
  isRunPanel,
  typedBody,
  type TypedPanelBody,
  liveActivities,
  runAccounts,
  runRelative,
  spendOf,
  totalTokens,
  type ContractStatus,
  type MonitorClient,
  type Problem,
  type Info,
  type RunState,
  type HostSummary,
  type RunSummary,
  type TaskOutcome,
} from '@contraagent/api';
import { localized, msg, str } from '@lit/localize';
import { LitElement, css, html, nothing, type PropertyValues, type TemplateResult } from 'lit';
import { customElement, property, query, state } from 'lit/decorators.js';
import { guard } from 'lit/directives/guard.js';
import { repeat } from 'lit/directives/repeat.js';
import { emit } from '../../core/events.js';
import { getLocale } from '../../core/i18n.js';
import type { OverviewChart } from '../../core/view-route.js';
import { facts, fmtDur, kindUnit, localTime, sentence, tokenCount } from '../../words/format.js';
import { costText } from '../../words/cost.js';
import { notStartedCause, outcomeLabel, stateCount, stopLabel } from '../../words/index.js';
import { runLimitLine, kpis } from '../../adapters/kpi-tiles.js';
import { applyTranscriptEvents, emptyTranscript } from '../../adapters/transcript/index.js';
import { stoppedAt } from '../../words/flow-calls.js';
import { base } from '@contraagent/elements/styles';
import { pill, statusWord } from '@contraagent/elements/primitives';
import { outcomeTone } from '../../lib/tone.js';
import { contractStatusLabel } from '../../words/contract.js';
import { codeStrings } from '../../words/panels.js';
import { taskChip } from '../shared/task-chip.js';
import '@contraagent/elements/code/define';
import '@contraagent/elements/segmented/define';
import '../lists/ca-proc-tree.js';
import './ca-spend-breakdown.js';
import './ca-model-usage.js';
import './ca-quota.js';
import './ca-services.js';
import './ca-pipeline-graph.js';
import './ca-run-driver.js';
import './ca-waterfall.js';
import type { CaWaterfall, ProblemMark } from './ca-waterfall.js';

/** The problems of each group listed (failed, not started, partly done); the rest are in the history. */
const PROBLEMS_SHOWN = 5;
/** The later tasks a failure stopped, shown as chips in its case. */
const STOPPED_SHOWN = 4;
/** The lines of a transcript's last message shown in a failure's case. */
const EXCERPT_LINES = 8;
/** The checked files' statuses that are a problem, in the order the figures name them. */
const BAD_OUTPUTS = ['invalid', 'refused', 'failed'] as const satisfies readonly ContractStatus[];

/** What a failure's case quotes: the source of a Python task's function, or the end of an agent task's transcript. */
type Excerpt = { kind: 'source'; code: string; start: number; path: string } | { kind: 'transcript'; text: string } | { kind: 'none' };

/** One problem as the list numbers it: the task, its group's word and tone, and, for a failure, the tasks it stopped. */
interface Listed {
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
 * The run on one page, in the order a reader checks it: the run's state and its
 * figures, grouped by what they answer (how far, what it cost, its outputs, its
 * agent sessions); the problems, one line each and numbered, the first failure
 * open as its case (its cause, what it stopped, the source or the transcript's
 * last words, where to go next), the tasks that recovered in one line; then
 * every task on one time axis (`<ca-waterfall>`), the problems' numbers on their
 * rows, or the pipeline graph in its place (`chart`); then where the tokens, the
 * cost and the subscription went, the process tree (while running), the resume
 * cursor and the pipeline's own panels. With `client`, a failure's case quotes
 * the task's source or its transcript.
 *
 * @fires ca-navigate - `{tab, stop?}`: a link to another tab or a panel; `{chart}`: the timeline or the pipeline graph was chosen; `{layer, unit, sel}`: a layer of the pipeline graph, or what is selected in it
 * @fires ca-open-task - `{key, view?}`: a task with a problem, or the task that started a service, was clicked
 */
@customElement('ca-overview')
@localized()
export class CaOverview extends LitElement {
  static override styles = [
    base,
    css`
      :host { display: block; container-type: inline-size; }
      .ov { display: flex; flex-direction: column; gap: 14px; }
      /* the run's state, its figures beside it, a group per question; the command line's button at the end */
      .head { display: grid; grid-template-columns: minmax(0, 1fr); gap: 10px 32px; align-items: start; padding-bottom: 12px; border-bottom: 1px solid var(--line); }
      .figs { display: flex; flex-wrap: wrap; gap: 8px 32px; margin: 0; }
      .fig { min-width: 0; }
      .fig dt { font-size: var(--font-size-xs); color: var(--text-muted); white-space: nowrap; }
      .fig dt a { color: inherit; }
      .fig dt a:hover { color: var(--accent); }
      .fig dd { margin: 2px 0 0; color: var(--text-2); white-space: nowrap; font-variant-numeric: tabular-nums; }
      .fig dd b { font-size: var(--font-size-lg); font-weight: 650; color: var(--text); }
      .fig dd .z, .fig dd .z b { color: var(--text-muted); font-weight: 400; }
      .fig dd [data-tone='failed'] { color: var(--status-failed); }
      .fig dd [data-tone='attention'] { color: var(--status-attention); }
      .fig .sub { display: block; font-size: var(--font-size-xs); color: var(--text-muted); }
      .pbar { display: flex; gap: 2px; width: 9rem; height: 4px; margin-top: 5px; }
      .pbar i { border-radius: 1px; background: var(--track); }
      .pbar i[data-tone='done'] { background: var(--status-done); }
      .pbar i[data-tone='failed'] { background: var(--status-failed); }
      .pbar i[data-tone='attention'] { background: var(--status-attention); }
      .pbar i[data-tone='running'] { background: var(--status-running); }
      button.cmd { justify-self: start; padding: 3px 10px; border-radius: var(--radius-md); border: 1px solid var(--line2); background: var(--panel); cursor: pointer;
        font-size: var(--font-size-xs); white-space: nowrap; }
      button.cmd:hover { border-color: var(--accent); }
      /* wide: the state and the command line's button on the first line, the figures in one line under them */
      @container (min-width: 600px) {
        .head { grid-template-columns: minmax(0, 1fr) auto; align-items: center; }
        .head > .figs { grid-column: 1 / -1; }
        .head > button.cmd { grid-area: 1 / 2; justify-self: end; }
      }
      /* the problems: a line each, numbered as their rows are; a case opens under its line */
      .probs { display: flex; flex-direction: column; gap: 2px; font-size: var(--font-size-sm); }
      .pl { display: flex; align-items: baseline; gap: 10px; min-width: 0; }
      .pl > .go { margin-inline-start: auto; display: flex; gap: 0 8px; flex: none; font-size: var(--font-size-xs); white-space: nowrap; }
      button.no { display: inline-grid; place-items: center; min-width: 1.5em; height: 1.5em; padding: 0 3px; border-radius: 999px; border: 1px solid var(--tone);
        background: none; color: var(--tone); font-size: 11px; font-weight: 600; line-height: 1; cursor: pointer; flex: none; align-self: center; }
      button.no:hover { background: var(--tone-bg); }
      button.line { display: flex; align-items: baseline; gap: 10px; min-width: 0; padding: 2px 0; background: none; border: 0; cursor: pointer; text-align: start; color: inherit; }
      button.line .nm { font-family: var(--mono); font-size: var(--font-size-xs); color: var(--text); white-space: nowrap; }
      button.line .why { font-family: var(--mono); font-size: var(--font-size-xs); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; min-width: 0; }
      button.line .why[data-tone='failed'] { color: var(--status-failed); }
      button.line .eff { font-size: var(--font-size-xs); color: var(--text-muted); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; min-width: 0; flex: 1 1 0; }
      button.line:hover .nm { color: var(--accent); }
      button.line .chev { color: var(--text-muted); display: inline-block; width: 10px; transition: transform 0.15s; flex: none; }
      button.line[aria-expanded='true'] .chev { transform: rotate(90deg); }
      /* a failure's case: its cause and what it stopped on the left, the source or the transcript on the right */
      .case { display: grid; grid-template-columns: minmax(0, 1fr); gap: 10px 20px; margin: 4px 0 8px calc(1.5em + 10px); padding: 10px 12px; border: 1px solid var(--line);
        border-radius: var(--radius-lg); background: var(--panel); }
      @container (min-width: 900px) { .case.quoted { grid-template-columns: minmax(0, 1fr) minmax(0, 1.1fr); } }
      .case .cause { font-family: var(--mono); font-size: var(--font-size-sm); white-space: pre-wrap; overflow-wrap: anywhere; }
      .case .cause[data-tone='failed'] { color: var(--status-failed); }
      .case .cause[data-tone='attention'] { color: var(--status-attention); }
      .case ul { margin: 6px 0 0; padding: 0; list-style: none; display: flex; flex-direction: column; gap: 3px; font-size: var(--font-size-xs); color: var(--text-2); }
      .case li { overflow-wrap: anywhere; }
      .case .chips { display: inline-flex; flex-wrap: wrap; gap: 4px; vertical-align: middle; }
      .case .acts { display: flex; flex-wrap: wrap; align-items: center; gap: 4px 14px; margin-top: 10px; font-size: var(--font-size-xs); }
      /* the command line's button heads the page; on a phone, where the head has no room for it, it is the case's */
      .case .acts button.cmd { display: none; }
      .case blockquote { margin: 0; padding: 8px 10px; border-left: 2px solid var(--line2); background: var(--well); font-size: var(--font-size-xs); white-space: pre-wrap;
        overflow-wrap: anywhere; color: var(--text-2); max-height: 12rem; overflow: auto; }
      .case cae-code { max-height: 14rem; }
      .rec { display: flex; flex-wrap: wrap; align-items: baseline; gap: 2px 12px; font-size: var(--font-size-xs); color: var(--text-2); }
      .rec > span[aria-hidden] { color: var(--status-done); }
      .more { font-size: var(--font-size-xs); margin-inline-start: calc(1.5em + 10px); }
      /* the tasks: the timeline, or the pipeline graph; the switch heads it */
      .flow { min-width: 0; }
      .flow cae-segmented { --cae-segmented-height: 22px; --cae-segmented-font-size: var(--font-size-xs); --cae-segmented-padding: 0 10px; }
      .flow > cae-segmented { margin-bottom: 8px; }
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
      /* a phone: the figures two to a row, a problem's line wraps under its name, the button of the command line in the case only */
      @container (max-width: 600px) {
        .figs { display: grid; grid-template-columns: 1fr 1fr; gap: 8px 16px; }
        .fig dd { white-space: normal; }
        .head > button.cmd { display: none; }
        .pl { flex-wrap: wrap; align-items: start; }
        button.line { flex: 1 1 0; flex-wrap: wrap; row-gap: 0; }
        button.line .why, button.line .eff { white-space: normal; flex-basis: 100%; overflow-wrap: anywhere; }
        .pl > .go { flex-basis: 100%; margin-inline-start: 0; padding-inline-start: calc(1.5em + 10px); }
        .case { margin-inline-start: 0; }
        .case :is(cae-code, blockquote) { display: none; }
        .case .acts button.cmd { display: inline-block; }
        .panel, .hairline-grid > * { padding: 10px 12px; }
      }
      @media (forced-colors: active) {
        .pbar { outline: 1px solid CanvasText; }
        .pbar i[data-tone] { background: CanvasText; }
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

  /** The problems whose case the reader opened or closed, by key: true open. The first failure is open until closed. */
  @state() private cases = new Map<string, boolean>();
  /** What each case quotes, by task key, once read. */
  @state() private excerpts = new Map<string, Excerpt>();
  /** The command line's button after a click: copied, or not. */
  @state() private copied: '' | 'ok' | 'no' = '';
  @query('ca-waterfall') private waterfall?: CaWaterfall | null;

  private reading = new Set<string>();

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
      ${this.problemList(listed)}
      <section class="flow enter">
        <h3 class="sr">${this.chart === 'graph' ? msg('Pipeline') : msg('Timeline')}</h3>
        ${this.chart === 'graph' ? this.switch() : nothing}
        ${
          this.chart === 'graph'
            ? html`<ca-pipeline-graph .plan=${s.plan} .forecast=${s.forecast} .journal=${s.journal} .run=${this.run} .layer=${this.layer} .unit=${this.unit} .sel=${this.sel} ?live=${live}></ca-pipeline-graph>`
            : html`<ca-waterfall .journal=${s.journal} .plan=${s.plan} .procs=${s.procs} ?live=${live} .run=${this.run}
                .marks=${new Map<string, ProblemMark>(listed.map((p) => [p.task.key, { n: p.n, tone: p.tone }]))}>${this.switch('corner')}</ca-waterfall>`
        }
      </section>
      ${parts.length ? html`<div class="hairline-grid band parts enter">${parts}</div>` : nothing}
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
    return html`<section class="head enter">
      <h3 class="sr">${msg('Run')}</h3>
      <ca-run-driver compact .procs=${s.procs} .summary=${this.summary} .plan=${s.plan} .host=${this.host}></ca-run-driver>
      <dl class="figs">${this.progressFig(live)}${this.costFig()}${this.outputsFig()}${live ? this.slotsFig() : nothing}${this.sessionsFig()}</dl>
      ${argv.length ? this.copyButton(argv) : nothing}
    </section>`;
  }

  /** How far the run is: its finished tasks of all, what runs and waits while it lives, and a bar of every task by how it is. */
  private progressFig(live: boolean) {
    const c = deriveRun(this.state.journal, this.state.plan).counts;
    const seg: [number, string][] = [
      [c.done + c.recovered + c.skipped + c.cancelled, 'done'],
      [c.partial + c.not_started + c.asked, 'attention'],
      [c.failed, 'failed'],
      [c.running, 'running'],
      [c.waiting, ''],
    ];
    const line = facts(
      live && c.running ? stateCount('running', c.running) : '',
      live && c.waiting ? stateCount('waiting', c.waiting) : '',
    );
    return html`<div class="fig">
      <dt>${msg('Progress')}</dt>
      <dd><b>${c.finished}</b>/${c.total} ${outcomeLabel('done')}${line ? html` <span class="z">| ${line}</span>` : nothing}
        <span class="pbar" role="img" aria-label=${facts(msg(str`${c.finished} of ${c.total} tasks done`), line)}>${seg
          .filter(([n]) => n)
          .map(([n, tone]) => html`<i style="flex:${n}" data-tone=${tone || nothing}></i>`)}</span></dd>
    </div>`;
  }

  /** What the run cost, and what it spent of its run cost limit. */
  private costFig() {
    const sp = spendOf(this.state.journal);
    const limit = this.state.plan.run_spend;
    if (!sp && !limit) return nothing;
    return html`<div class="fig">
      <dt>${msg('Cost')}</dt>
      <dd><b class=${sp?.cost ? '' : 'z'}>${costText(sp?.cost ?? 0, sp?.unknown ?? 0)}</b>
        ${limit ? html`<span class="sub" data-tone=${limit.spent_usd >= limit.max_run_spend_usd ? 'attention' : nothing}>${runLimitLine(limit)}</span>` : nothing}</dd>
    </div>`;
  }

  /** The checked files: how many passed of all, and each status that is a problem. */
  private outputsFig() {
    const { contracts, tally } = this.state.outputs;
    if (!contracts.length) return nothing;
    const total = Object.values(tally).reduce((a, n) => a + n, 0);
    return html`<div class="fig">
      <dt title=${msg('Checked files (OutputContract, InputContract)')}><a href="#" @click=${(e: Event) => this.nav(e, () => this.go('outputs'))}>${msg('Outputs')}</a></dt>
      <dd><b>${tally.valid}</b>/${total} ${contractStatusLabel('valid')}${BAD_OUTPUTS.filter((k) => tally[k]).map(
        (k) => html` | <span data-tone="failed">${contractStatusLabel(k)} ${tally[k]}</span>`,
      )}</dd>
    </div>`;
  }

  /** While the run lives: the tasks running now of the most it runs at once. */
  private slotsFig() {
    const busy = liveActivities(this.state.procs).length;
    const max = this.state.procs?.max_workers || 0;
    return html`<div class="fig">
      <dt title=${msg('Limit: max_concurrent')}>${msg('Running at once')}</dt>
      <dd><b class=${busy ? '' : 'z'}>${busy}</b>${max ? `/${max}` : ''}</dd>
    </div>`;
  }

  /** The agent sessions: how many, their time summed, and their tokens. */
  private sessionsFig() {
    const k = kpis(this.state.journal);
    const sp = spendOf(this.state.journal);
    if (!k.launches && !sp) return nothing;
    return html`<div class="fig">
      <dt>${msg('Agent sessions')}</dt>
      <dd><b class=${k.launches ? '' : 'z'}>${k.launches}</b> <span class="z">| ${facts(
        msg(str`${fmtDur(k.launchWall)} in all`),
        sp ? msg(str`${tokenCount(totalTokens(sp))} tokens`) : '',
      )}</span></dd>
    </div>`;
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
    return html`<button type="button" class="cmd" title=${argv.join(' ')} @click=${copy}>${
      this.copied === 'ok' ? msg('Copied') : this.copied === 'no' ? msg('Not copied') : msg('Copy command line')
    }</button>`;
  }

  // ---- the problems ----

  /** The problems, numbered: the failed tasks, then those not started for a reason of their own, then the partly done; the first few of each. */
  private listed(): Listed[] {
    const { failed, notStarted, partial } = deriveRun(this.state.journal, this.state.plan).problems;
    const out: Listed[] = [];
    const add = (task: TaskOutcome, tone: Listed['tone'], stopped: TaskOutcome[] = []) =>
      out.push({ n: out.length + 1, task, tone, stopped });
    failed.slice(0, PROBLEMS_SHOWN).forEach((p: Problem) => add(p.task, 'failed', p.stopped));
    notStarted.slice(0, PROBLEMS_SHOWN).forEach((t) => add(t, 'attention'));
    partial.slice(0, PROBLEMS_SHOWN).forEach((t) => add(t, 'attention'));
    return out;
  }

  /** A problem's case is open: as the reader left it, else open for the first failure only. */
  private isOpen(p: Listed): boolean {
    return this.cases.get(p.task.key) ?? (p.n === 1 && p.task.outcome === 'failed');
  }

  private problemList(listed: Listed[]) {
    const { failed, notStarted, partial, recovered } = deriveRun(this.state.journal, this.state.plan).problems;
    const rec = this.recoveredLine(recovered.length);
    if (!listed.length && rec === nothing) return nothing;
    return html`<section class="probs enter" aria-label=${msg('Problems')}>
      ${repeat(
        listed,
        (p) => p.task.key,
        (p) => this.problem(p),
      )}
      ${this.moreInHistory(failed.length, 'bad')}${this.moreInHistory(notStarted.length, 'invalid_input')}${this.moreInHistory(partial.length, 'partial')}
      ${rec}
    </section>`;
  }

  /** A problem in one line: its number (a link to its row), how it ended, its name, its cause and first effect; its case under it when open. */
  private problem(p: Listed) {
    const t = p.task;
    const open = this.isOpen(p);
    const effects = this.effects(p);
    const cause = this.cause(t);
    const toggle = () => (this.cases = new Map(this.cases).set(t.key, !open));
    return html`<div class="prob">
      <div class="pl">
        <button type="button" class="no" data-tone=${p.tone} title=${msg('Show in timeline')} aria-label=${msg(str`Problem ${p.n}: show in timeline`)}
          @click=${() => this.toRow(t.key)}>${p.n}</button>
        <button type="button" class="line" aria-expanded=${open ? 'true' : 'false'} @click=${toggle}>
          <span class="chev" aria-hidden="true">›</span>
          ${statusWord({ text: outcomeLabel(t.outcome), tone: outcomeTone(t.outcome) })}
          <span class="nm">${kindUnit(t)}</span>
          <span class="why" data-tone=${p.tone} title=${cause}>${cause}</span>
          ${open || !effects.length ? nothing : html`<span class="eff">${effects[0]!.text}</span>`}
        </button>
        ${
          open
            ? nothing
            : html`<span class="go">
              <a class="lnk" href="#" @click=${(e: Event) => this.nav(e, () => this.open(t))}>${msg('Task detail')}</a>
              ${t.outcome === 'failed' ? html`<a class="lnk" href="#" @click=${(e: Event) => this.nav(e, () => this.go('journal', 'bad'))}>${msg('Failed attempts in history')}</a>` : nothing}
            </span>`
        }
      </div>
      ${open ? this.caseOf(p, cause, effects) : nothing}
    </div>`;
  }

  /** A problem's case: its cause in full, the try it ended on, what it stopped, and the source or the transcript's last words. */
  private caseOf(p: Listed, cause: string, effects: { text: string; chips?: TemplateResult }[]) {
    const t = p.task;
    const last = t.tries[t.tries.length - 1] ?? t.attempts[t.attempts.length - 1];
    const ex = this.excerpts.get(t.key);
    const argv = this.state.procs?.argv ?? [];
    const quote =
      ex?.kind === 'source'
        ? html`<cae-code .code=${ex.code} language="python" .start=${ex.start} path=${ex.path} label=${ex.path} .maxLines=${400} .strings=${codeStrings()}></cae-code>`
        : ex?.kind === 'transcript'
          ? html`<blockquote title=${msg('Last message of the transcript')}>${ex.text}</blockquote>`
          : nothing;
    return html`<div class="case ${quote === nothing ? '' : 'quoted'}">
      <div>
        <div class="meta">${facts(
          isPython(t) ? msg('Python task') : msg('Agent task'),
          last ? msg(str`Attempt ${(last.attempt ?? 0) + 1}`) : '',
          last ? stopLabel(last.stop) : '',
          last ? localTime(last.ts, true) : '',
        )}</div>
        <div class="cause" data-tone=${p.tone}>${cause}</div>
        ${effects.length ? html`<ul>${effects.map((e) => html`<li>${e.text}${e.chips ?? nothing}</li>`)}</ul>` : nothing}
        <div class="acts">
          <a class="lnk" href="#" @click=${(e: Event) => this.nav(e, () => this.open(t))}>${msg('Task detail')}</a>
          ${t.outcome === 'failed' ? html`<a class="lnk" href="#" @click=${(e: Event) => this.nav(e, () => this.go('journal', 'bad'))}>${msg('Failed attempts in history')}</a>` : nothing}
          ${argv.length ? this.copyButton(argv) : nothing}
        </div>
      </div>
      ${quote}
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

  /** What a problem did beyond itself: the flow calls it stopped, its files not written, the later tasks it kept from starting. */
  private effects(p: Listed): { text: string; chips?: TemplateResult }[] {
    const t = p.task;
    const out: { text: string; chips?: TemplateResult }[] = [];
    for (const f of this.state.plan.flow_calls ?? []) if (f.raised_by === t.key) out.push({ text: stoppedAt(f, this.run) });
    for (const c of this.state.outputs.contracts) {
      if (c.key !== t.key) continue;
      for (const o of c.outputs ?? []) {
        if (o.status && o.status !== 'valid') out.push({ text: facts(runRelative(o.path, this.run), contractStatusLabel(o.status)) });
      }
    }
    if (p.stopped.length) {
      out.push({
        text: p.stopped.length === 1 ? msg('1 later task not started') : msg(str`${p.stopped.length} later tasks not started`),
        chips: html` <span class="chips">${p.stopped.slice(0, STOPPED_SHOWN).map((x) => taskChip(this, kindUnit(x), x))}${
          p.stopped.length > STOPPED_SHOWN ? html`<span class="meta">${msg(str`${p.stopped.length - STOPPED_SHOWN} more`)}</span>` : nothing
        }</span>`,
      });
    }
    return out;
  }

  /** The tasks that recovered and those that took corrections or a model switch, in one line; nothing when none did. */
  private recoveredLine(recovered: number) {
    const k = kpis(this.state.journal);
    if (!recovered && !k.fixupTasks && !k.switchTasks) return nothing;
    const link = (text: string, stop: string) =>
      html`<a class="lnk" href="#" @click=${(e: Event) => this.nav(e, () => this.go('journal', stop))}>${text}</a>`;
    return html`<div class="rec" role="group" aria-label=${sentence(outcomeLabel('recovered'))}>
      <span aria-hidden="true">✓</span>
      ${recovered ? link(stateCount('recovered', recovered), 'retried') : nothing}
      ${k.fixupTasks ? link(msg(str`${k.fixupTasks} tasks with corrections`), 'fixup') : nothing}
      ${k.switchTasks ? html`<span>${msg(str`${k.switchTasks} tasks with model switches`)}</span>` : nothing}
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
        if (src?.text) ex = { kind: 'source', code: src.text, start: def?.line || 1, path: runRelative(def?.file || src.path, this.run) };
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
      runAccounts(s.journal).length || s.plan.rests?.length
        ? html`<section>
          <h3 title=${msg('Account-wide | first and last reading per account | read at each agent session start')}>${msg('Subscription usage')}</h3>
          <ca-quota .journal=${s.journal} .caps=${s.plan.quota_caps ?? []} .rests=${s.plan.rests ?? []} .rule=${s.plan.quota_rule ?? ''} ?live=${live}></ca-quota>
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
