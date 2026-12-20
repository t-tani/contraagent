import {
  deriveRun,
  mergeEmitted,
  type EmittedLife,
  type JournalRow,
  type LaunchEvent,
  type MonitorClient,
  type Plan,
  type TaskAsk,
  type TaskDetail,
  type TaskNotice,
  type TaskOutcome,
  type UpstreamTask,
} from '@contraagent/api';
import { localized, msg } from '@lit/localize';
import { LitElement, html, nothing, type PropertyValues } from 'lit';
import { customElement, property, query, state } from 'lit/decorators.js';
import { keyed } from 'lit/directives/keyed.js';
import { emit, type RoundInfo, type RoundsChangedDetail } from '../../core/events.js';
import { TASK_VIEWS, type TaskView } from '../../core/view-route.js';
import { FollowEndController } from '../../controllers/follow-end.js';
import { TaskDetailController } from '../../controllers/task-detail.js';
import { RovingFocusController } from '@contraagent/elements/primitives';
import { base } from '@contraagent/elements/styles';
import { executorIconStyles } from '../../words/executor.js';
import { contractStyles } from '../shared/contract-parts.js';
import './ca-transcript.js';
import type { CaTranscript } from './ca-transcript.js';
import { tagStyles } from '@contraagent/elements/transcript';
import { goesOn, isPy, type TaskContext } from './context.js';
import { taskHeader, taskWho } from './header.js';
import { noTranscript } from './panes/transcript.js';
import { inputPane, outputPane } from './panes/io.js';
import { definitionPane } from './panes/definition.js';
import { itemCount, lifePane, LifeState, livesOf, shownLife, waitsForAnswer, type Life } from './panes/life.js';
import { lifeViewLabel, lifeViewTip } from '../../words/life.js';
import { outcomeLabel } from '../../words/outcome.js';
import { taskViewStyles } from './styles.js';

/** Each view's tab label, in the current locale (call at render time). */
const viewLabel = (): Record<TaskView, string> => ({
  transcript: msg('Transcript'),
  life: lifeViewLabel(),
  input: msg('Input'),
  output: msg('Output', { id: 'view-output', desc: 'Tab: the files a task wrote' }),
  definition: msg('Definition'),
});

/** How the transcript is drawn beside each view: whole on its own view, only its round picker beside the input, hidden beside the others. */
const TRANSCRIPT_MODE: Record<TaskView, CaTranscript['mode']> = {
  transcript: 'full',
  life: 'none',
  input: 'tabs',
  output: 'none',
  definition: 'none',
};

/**
 * One task: a short header (its name, how it ended, a line of facts); the rest
 * about it (who ran it, every finished attempt), beside the views on a wide view and
 * under the facts line, while open, on a narrow one; and the views of it: the
 * transcript (live), what it sent and was sent while it ran, one life at a time (live,
 * for a task that emitted rows, asked the flow code a question or was sent a notice:
 * its rows, its questions with their answers and its notices, in the order sent), its
 * input (params, upstream outputs, declared inputs, the prompt), its output (files
 * against their contracts, the result, who uses it) and its definition. Sends `ca-navigate` with `view` or `round`, and
 * `ca-open-task` for a linked task.
 *
 * @fires ca-navigate - `{view}` or `{round}`: another view or round of this task
 * @fires ca-open-task - `{key}`: an upstream or downstream task was clicked
 */
@customElement('ca-task-view')
@localized()
export class CaTaskView extends LitElement {
  static override styles = [base, contractStyles, tagStyles, executorIconStyles, taskViewStyles];

  @property({ attribute: false }) client!: MonitorClient;
  @property({ attribute: 'base-url' }) baseUrl = '';
  @property() run = '';
  /** A task key; null when there is no task to show. */
  @property({ attribute: false }) taskKey: string | null = null;
  @property() view: TaskView = 'transcript';
  /** The round shown, 1-based; null follows the latest. */
  @property({ attribute: false }) round: number | null = null;
  /** The run is live. */
  @property({ type: Boolean }) live = false;
  /** The whole run's journal: the subscription readings other tasks took after this one, and what happened to the tasks it reads from. Optional. */
  @property({ attribute: false }) journal: JournalRow[] = [];
  /** The run's plan: whether a task with no attempt is waiting or not started, and which earlier task stopped it. Optional. */
  @property({ attribute: false }) plan: Plan | null = null;
  /** Read from an export (`Info.export`): it holds no transcript. */
  @property({ type: Boolean }) exported = false;
  /** The run is a replay that also launched (`mixedReplay`): each attempt played from its recording is marked. */
  @property({ type: Boolean, attribute: 'replay-marks' }) replayMarks = false;
  /** The rows each task emitted, by task key, as the run feed brings them (`RunState.emitted`): this task's are added to its detail's. Optional. */
  @property({ attribute: false }) emitted: Readonly<Record<string, EmittedLife[]>> = {};
  /** Each task's notices, by task key, as the run feed brings them (`RunState.notices`): this task's replace its detail's. Optional. */
  @property({ attribute: false }) notices: Readonly<Record<string, TaskNotice[]>> = {};
  /** Each task's questions with their answers, by task key, as the run feed brings them (`RunState.asks`): this task's replace its detail's. Optional. */
  @property({ attribute: false }) asks: Readonly<Record<string, TaskAsk[]>> = {};

  private readonly detail = new TaskDetailController(this);
  @query('ca-transcript') private transcriptEl?: CaTranscript;
  @state() private launches: (LaunchEvent | null)[] = [];
  @state() private shownRound = -1;
  @state() private rounds: RoundInfo[] = [];
  /** The rest about the task is shown under its header (a narrow view; a wide one shows it beside the views). */
  @state() private more = false;
  /** What happened to every task of the run (`deriveRun` of `journal` and `plan`), by key. */
  private outcomes: ReadonlyMap<string, TaskOutcome> = new Map();
  /** The task's lives (its detail's rows, questions and notices with those the feed brought) and what they were made of: made again only when one changed. */
  private lives: { from: readonly unknown[]; value: Life[] } = { from: [], value: [] };
  /** The life the reader chose to see; null shows the latest. */
  @state() private shownLife: number | null = null;
  /** What arrived in the task's lives a moment ago, the values open in them and the value copied. */
  private readonly lifeState = new LifeState(this);
  /** The lives `lifeState` took last. */
  private taken: Life[] | null = null;
  /** The view scrolls (`.pane`): the life view follows its end while the reader is there. */
  private readonly follow = new FollowEndController(this, () => this.renderRoot.querySelector<HTMLElement>('.pane'));
  /** The task and the life the life view was placed in last (`task:life`); null while another view is shown. */
  private placed: string | null = null;
  /** The life view was placed at its end. */
  private placedEnd = false;
  /** The task goes on in a live run (`goesOn`). */
  private going = false;
  /** The detail shown: the one fetched, with the task's attempts the run's journal brought since (`journal`); null while it loads. */
  private shown: TaskDetail | null = null;
  /** The detail fetched that `shown` was made from. */
  private shownFrom: TaskDetail | null = null;
  /** The task runs now: the plan says so, or, for a task the plan does not list, its detail came with sessions running. */
  private running = false;
  /** The task's state and its number of attempts when its detail was asked for last. */
  private fetchedAt = '';

  protected override willUpdate(changed: PropertyValues<this>): void {
    const opened = changed.has('run') || changed.has('taskKey') || changed.has('client');
    if (opened) {
      this.detail.load(this.client, this.run, this.taskKey);
      this.launches = [];
      this.shownRound = -1;
      this.rounds = [];
      this.shownLife = null;
      this.lifeState.reset();
      this.taken = null;
    }
    this.outcomes = this.plan ? deriveRun(this.journal, this.plan).outcomes : new Map<string, TaskOutcome>();
    const key = this.taskKey;
    // A live task's detail changes as it runs (its sessions, its transcript, its checked files): fetched again
    // whenever its state or its attempts change, the detail held shown until the new one comes.
    const state = key ? `${this.outcomes.get(key)?.outcome ?? ''}|${this.journal.filter((r) => r.key === key).length}` : '';
    if (opened) this.fetchedAt = state;
    else if (state !== this.fetchedAt) {
      this.fetchedAt = state;
      this.detail.refresh(this.client, this.run, key);
    }
    const fetched = this.detail.value;
    // An attempt that ended after the detail came: the journal has it, the detail does not. Made again only when one came.
    const attempts = fetched ? this.journal.filter((r) => r.key === fetched.key) : [];
    if (!fetched || attempts.length <= fetched.rows.length) this.shown = fetched;
    else if (this.shownFrom !== fetched || this.shown?.rows.length !== attempts.length) this.shown = { ...fetched, rows: attempts };
    this.shownFrom = fetched;
    const d = this.shown;
    const planned = d ? this.outcomes.get(d.key)?.outcome : undefined;
    this.running = !!d && this.live && (planned ? planned === 'running' : d.launches.length > 0);
    const fed = key ? this.emitted[key] : undefined;
    const asks = (key ? this.asks[key] : undefined) ?? d?.asks ?? [];
    const notices = (key ? this.notices[key] : undefined) ?? d?.notices ?? [];
    const from = [d?.emitted, fed, asks, notices];
    if (from.some((x, i) => x !== this.lives.from[i])) {
      this.lives = { from, value: livesOf(mergeEmitted(d?.emitted ?? [], fed ?? []), asks, notices) };
    }
    this.going = !!d && goesOn({ detail: d, live: this.running, outcomes: this.outcomes, runLive: this.live });
    if (d) this.placeLife(d);
  }

  /**
   * What the life view does with what arrived: tint it (never what its task's detail first shows),
   * and keep the end in view while the reader is there. A life just shown opens at its end while
   * the task goes on in it (its detail came with sessions running, or the run says so, which may
   * come later: then the life moves to its end if the reader has not moved it), else at its start.
   */
  private placeLife(d: TaskDetail): void {
    const lives = this.lives.value;
    const shown = this.shownView(d) === 'life' ? shownLife(lives, this.shownLife) : undefined;
    if (lives !== this.taken) {
      this.taken = lives;
      if (this.lifeState.take(lives) && shown) this.follow.arrive();
    }
    const at = shown ? `${d.key}:${shown.life}` : null;
    const end = !!shown && shown === lives[lives.length - 1] && (this.going || d.launches.length > 0);
    const unmoved = !this.renderRoot.querySelector('.pane')?.scrollTop;
    if (shown && (at !== this.placed || (end && !this.placedEnd && unmoved))) {
      this.follow.show(end ? 'end' : 'start');
      this.placedEnd = end;
    }
    this.placed = at;
  }

  /**
   * The view shown: a Python task has no transcript, so it opens on its output, or, when its last
   * attempt raised, on its definition, where the source marks the line; a task that emitted no rows,
   * asked no question and was sent no notice has no life view.
   */
  private shownView(d: TaskDetail): TaskView {
    const view = this.view === 'life' && !this.lives.value.length ? 'transcript' : this.view;
    if (view !== 'transcript' || !isPy(d) || d.stream) return view;
    return d.rows[d.rows.length - 1]?.raised?.line ? 'definition' : 'output';
  }

  private revealSearch(query: string, nth: number): void {
    const at = this.transcriptEl?.revealWebSearch(query, nth);
    emit(this, 'ca-navigate', at ? { view: 'transcript', round: at.round } : { view: 'transcript' });
  }

  override render() {
    const key = this.taskKey;
    if (!key) {
      return html`<div class="blank"><b>${msg('No task selected')}</b></div>`;
    }
    const d = this.shown;
    if (!d) return html`<div class="taskmeta meta"><strong>${key}</strong> ${msg('Loading…')}</div>`;
    const c: TaskContext = {
      host: this,
      run: this.run,
      detail: d,
      live: this.running,
      journal: this.journal,
      plan: this.plan,
      outcomes: this.outcomes,
      launches: this.launches,
      shownRound: this.shownRound,
      rounds: this.rounds,
      exported: this.exported,
      replayMarks: this.replayMarks,
      asks: this.lives.value.flatMap((l) => l.asks),
      runLive: this.live,
    };
    const view = this.shownView(d);
    const header = taskHeader(
      c,
      key,
      (q, nth) => this.revealSearch(q, nth),
      this.more,
      () => (this.more = !this.more),
    );
    return html`<div class="tv ${header.more ? '' : 'solo'}">${header.head} ${this.renderViews(d, view, waitsForAnswer(this.lives.value, this.going))}
      <div class="body" id="tv-body" role="tabpanel" aria-labelledby=${`tv-${view}`}>${
        d.stream
          ? html`<ca-transcript .run=${this.run} .stream=${d.stream} base-url=${this.baseUrl} .client=${this.client} .live=${c.live} .shownWho=${taskWho(c)}
            .rows=${d.rows} .round=${this.round} mode=${TRANSCRIPT_MODE[view]}
            @ca-rounds=${(e: CustomEvent<RoundsChangedDetail>) => {
              this.launches = e.detail.launches;
              this.shownRound = e.detail.shown;
              this.rounds = e.detail.rounds;
            }}></ca-transcript>`
          : view === 'transcript'
            ? noTranscript(c)
            : nothing
      }
      ${view !== 'transcript' ? keyed(view, html`<div class="pane">${this.renderPane(c, view)}</div>`) : nothing}</div></div>`;
  }

  /** One tab stop for the views' tab list. */
  private readonly viewFocus = new RovingFocusController(this, {
    items: () => [...this.renderRoot.querySelectorAll<HTMLElement>('.tviews [role="tab"]')],
    layout: 'horizontal',
    wrap: true,
  });

  /** The views' tabs, each with its count; while a question waits for its answer (`waits`), the count of what was sent and received in the tone of a state needing attention. */
  private renderViews(d: TaskDetail, view: TaskView, waits: boolean) {
    const io = d.io;
    const py = isPy(d) && !d.stream;
    const lives = this.lives.value;
    const n: Partial<Record<TaskView, number>> = {
      life: itemCount(lives),
      input:
        new Set([
          ...io.inputs.map((o) => o.path),
          ...(io.input_files ?? []).map((f) => f.path),
          ...io.upstream.filter(readsFrom).flatMap((u) => u.outputs.map((o) => o.path)),
        ]).size + Object.keys(io.params).length,
      output: io.outputs.length,
    };
    const shown = TASK_VIEWS.filter((id) => !(py && id === 'transcript') && (id !== 'life' || lives.length));
    // Tab comes into the list on the selected view; the arrow keys, Home and End move between the views.
    this.viewFocus.current = Math.max(0, shown.indexOf(view));
    return html`<div class="tviews" role="tablist" aria-label=${msg('Task detail')} data-scroll="x">
      ${shown.map((id) => {
        const label = viewLabel()[id];
        const asked = id === 'life' && waits;
        return html`<button type="button" role="tab" id=${`tv-${id}`} aria-selected=${id === view ? 'true' : 'false'} aria-controls="tv-body" class="tview ${id === view ? 'sel' : ''}"
          title=${id === 'life' ? lifeViewTip() : nothing} @click=${() => emit(this, 'ca-navigate', { view: id })}>
          ${label}${
            n[id]
              ? html`<span class="badge" data-tone=${asked ? 'attention' : nothing}>${n[id]}${asked ? html`<span class="sr">, ${outcomeLabel('asked')}</span>` : nothing}</span>`
              : nothing
          }
        </button>`;
      })}
    </div>`;
  }

  private renderPane(c: TaskContext, view: TaskView) {
    if (view === 'life') return lifePane(c, this.lives.value, this.shownLife, (life) => (this.shownLife = life), this.lifeState);
    if (view === 'input') return inputPane(c);
    if (view === 'output') return outputPane(c);
    return definitionPane(c);
  }
}

declare global {
  interface HTMLElementTagNameMap {
    'ca-task-view': CaTaskView;
  }
}

/** An earlier task this one reads from or waits for (not one it was only created after); every one of an export written before lineage. */
const readsFrom = (u: UpstreamTask): boolean => !u.lineage?.length || u.lineage.some((l) => l !== 'created_from');
