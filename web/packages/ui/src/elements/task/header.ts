// The top of `ca-task-view`: the task's name, how it ended and a line of facts;
// then the rest about it (who ran it, what it spent, a chip per finished attempt).
import {
  deferredBox,
  deferredIn,
  isLaunched,
  runReadings,
  runRelative,
  spendOf,
  totalTokens,
  tryQuota,
  type JournalRow,
  type PlanNode,
  type Spend,
  type TaskLaunch,
} from '@contraagent/api';
import { msg, str } from '@lit/localize';
import { html, nothing, type TemplateResult } from 'lit';
import { toneAttr } from '@contraagent/elements';
import { pill } from '@contraagent/elements/primitives';
import {
  facts,
  fmtDur,
  kindUnit,
  listText,
  localTime,
  tokenCount,
  unreadEvents,
  usageUnknown,
  usageUnknownWords,
} from '../../words/format.js';
import { allFlatRate, billedFact, billedWords, costText, costTip, flatRate, flatRateTip } from '../../words/cost.js';
import {
  attemptNames,
  deferredText,
  changedFiles,
  changedFilesTip,
  changeLabel,
  credentialLabel,
  credentialTip,
  locksLabel,
  locksTip,
  modelSwitch,
  outcomeLabel,
  priorityText,
  priorityTip,
  replayedLabel,
  replayedTip,
  stopLabel,
  workingDirectoryText,
  workingDirectoryTip,
  type ChangeKind,
} from '../../words/index.js';
import { contextWarnedText, contextWarnedTip, peakContextLine, peakContextTip, peakTry } from '../../words/context.js';
import { readingShort, readingTip } from '../../words/quota.js';
import { safetyStopCount, safetyStopLine, safetyStopTip } from '../../words/safety.js';
import { customColumnTip, customValues } from '../../words/row-extras.js';
import { divergenceTip, divergenceWord, rerunLine, rerunOf } from '../../words/rerun.js';
import { stoppedAt } from '../../words/flow-calls.js';
import { cancelReason } from '../../words/cancel.js';
import { isStop, type Tone } from '../../lib/tone.js';
import '@contraagent/elements/json-tree/define';
import { tagChips, type TranscriptTag } from '@contraagent/elements/transcript';
import { correctionCount } from '../../adapters/filters.js';
import { agentLabel, launchWho, whoTags, type Who } from '../../adapters/transcript/who.js';
import { questionNumber } from '../../words/asks.js';
import { correctionsOf, hadSession, isPy, notStartedWhy, stateOf, type TaskContext } from './context.js';

/** Keys of `TaskDetail` the header shows itself; any other key (a `task_detail` callback's) is shown as JSON. */
const SHOWN_KEYS = new Set([
  'key',
  'rows',
  'launches',
  'stream',
  'task_detail_error',
  'definition',
  'io',
  'row_extras',
  'emitted',
  'notices',
  'asks',
]);

/** The question a task that waits for an answer waits on: its latest life's newest question with no answer, `Question #2 | {"tests": ...}`; '' when the run has not told it yet. */
function awaitedQuestion(c: TaskContext): string {
  const latest = Math.max(...c.asks.map((q) => q.life));
  const q = c.asks.findLast((a) => a.life === latest && !a.answer);
  return q ? facts(questionNumber(q.number + 1), JSON.stringify(q.question)) : '';
}

/** What happened to a task, as its header says it (`verdict`). */
interface Verdict {
  head: string;
  why: string;
  tone: Tone;
}

/** The status mark and the word a screen reader says for it: a partly done attempt is ok, with the mark of a state needing attention. */
const mark = (r: JournalRow) =>
  r.stop === 'partial'
    ? html`<span aria-hidden="true">◌</span><span class="sr">${outcomeLabel('partial')}</span>`
    : html`<span aria-hidden="true">${r.ok ? '✓' : '✕'}</span><span class="sr">${r.ok ? msg('passed') : msg('failed')}</span>`;

/**
 * What happened to the task: a short state (`head`), the cause or the first error behind it (`why`, '' when
 * there is none) and its tone (`failed`, `attention`, `muted`, or none). The header shows the state on its facts
 * line and the cause on a line of its own, so a long cause does not push the facts apart.
 */
function verdict(c: TaskContext): Verdict {
  const rows = c.detail.rows;
  const last = rows[rows.length - 1];
  const state = stateOf(c);
  switch (state) {
    case 'running':
      return { head: msg('Running'), why: '', tone: 'neutral' };
    case 'asked':
      return { head: msg('Waiting for an answer'), why: awaitedQuestion(c), tone: 'attention' };
    case 'waiting': {
      const node = c.plan?.nodes.find((n) => n.key === c.detail.key);
      const cause = node?.deferred_cause;
      const why = node?.deferred ? deferredText(cause, node.deferred, deferredIn(c.plan, cause), deferredBox(c.plan, cause)) : '';
      return why ? { head: msg('Not run'), why, tone: 'attention' } : { head: msg('Waiting'), why: '', tone: 'muted' };
    }
    case 'skipped':
      return { head: msg('Skipped'), why: '', tone: 'muted' };
    case 'cancelled': {
      const node = c.plan?.nodes.find((n) => n.key === c.detail.key);
      return {
        head: msg('Cancelled', {
          id: 'verdict-cancelled',
          desc: 'A task stopped, or never started, because the flow code cancelled it or no part of the pipeline waited for its result any longer',
        }),
        why: cancelReason(node?.cancelled, node?.cancelled_cause) || runRelative(last?.reason, c.run),
        tone: 'muted',
      };
    }
    case 'not_started':
      return { head: msg('Not started'), why: notStartedWhy(c), tone: 'attention' };
    case 'partial': {
      // An agent task's partial reason is the stop its launch ended on (`partial_on`): said in words.
      const why = last?.reason && isStop(last.reason) ? stopLabel(last.reason) : runRelative(last?.reason, c.run);
      return { head: msg('Partly done'), why, tone: 'attention' };
    }
    case 'failed': {
      const tries = rows.filter(isLaunched).length;
      const why = runRelative(last?.reason, c.run) || stopLabel(last?.stop);
      return {
        head: tries > 1 ? msg(str`Failed on all ${tries} attempts`) : msg('Failed', { id: 'verdict-failed', desc: 'A task that failed' }),
        why,
        tone: 'failed',
      };
    }
    default:
      return last ? doneVerdict(c, last) : { head: outcomeLabel(state), why: '', tone: 'neutral' };
  }
}

/** The verdict of a task done: what it took when it was not done at once (failed attempts, corrections, a model switch). */
function doneVerdict(c: TaskContext, last: JournalRow): Verdict {
  const tries = c.detail.rows.filter(isLaunched);
  const fails = tries.filter((r) => !r.ok);
  if (fails.length) {
    const why = runRelative(fails[0]?.reason, c.run) || stopLabel(fails[0]?.stop);
    return { head: msg(str`Done on attempt ${tries.length}`), why: msg(str`First failure: ${why}`), tone: 'neutral' };
  }
  const corrections = correctionCount(last);
  if (corrections > 0) {
    // The checks it failed are the output's and the transcript's correction round's to say.
    return {
      head: corrections === 1 ? msg('Done after 1 correction') : msg(str`Done after ${corrections} corrections`),
      why: '',
      tone: 'neutral',
    };
  }
  const sw = modelSwitch(last.hops, null, last.skipped_hops);
  if (sw) return { head: msg('Done after a model switch'), why: sw, tone: 'neutral' };
  return { head: msg('Done'), why: '', tone: 'neutral' };
}

/** The model of the latest round, as its launch named it (`--model`). */
function streamModel(c: Pick<TaskContext, 'launches'>): string {
  for (let i = c.launches.length - 1; i >= 0; i--) {
    const l = c.launches[i];
    const m = l ? launchWho(l).model : '';
    if (m) return m;
  }
  return '';
}

/** Who ran the task, as its header names it: the running session's agent, model and role, else the latest attempt's. */
export function taskWho(c: Pick<TaskContext, 'detail' | 'launches'>): Who {
  const { rows, launches } = c.detail;
  const lastRow = rows.slice().sort((a, b) => String(a.ts).localeCompare(String(b.ts)))[rows.length - 1];
  const lc0 = launches[0];
  return {
    agent: agentLabel(lc0?.cmd ? lc0.cmd.split(' ')[0] : lastRow?.agent),
    // The journal may not name the model (an agent that does not report it): fall back to the one the transcript shows.
    model: lc0?.model || lastRow?.model || streamModel(c),
    role: lc0?.role || '',
  };
}

/** The header of a task (`head`), and whether it holds more than its name, its facts and its cause (`more`): the rest about the task. */
export interface TaskHeader {
  head: TemplateResult;
  more: boolean;
}

/**
 * The header of task `key`: its name; one line of facts (its state, its cost, its time);
 * and the cause behind the state, when there is one. Under them, `.tm-more`: everything else
 * about the task, who ran it among it, when there is any. A narrow view shows it while `open`,
 * the facts line being its button (`toggle`); a wide one shows it beside the views.
 * `onSearch(query, nth)` is called when the reader picks one of its web searches (the
 * nth with that query).
 */
export function taskHeader(
  c: TaskContext,
  key: string,
  onSearch: (query: string, nth: number) => void,
  open: boolean,
  toggle: () => void,
): TaskHeader {
  const d = c.detail;
  const { rows, launches } = d;
  const py = isPy(d);
  const tries = rows.filter(isLaunched);
  const { head, why, tone } = verdict(c);
  const kindName = py ? msg('Python task') : msg('Agent task');
  const node = c.plan?.nodes.find((n) => n.key === d.key);
  const named = rows[0] ?? node;
  const spend = spendOf(rows);
  const wall = tries.reduce((t, r) => t + (r.wall_s || 0), 0);
  const hops = rows.flatMap((r) => r.hops ?? []);
  const flat = spend !== null && allFlatRate(hops);
  const cost = flat ? flatRate() : spend ? costText(spend.cost, spend.unknown) : '';
  const costTitle = flat ? flatRateTip(hops) : spend ? costTip(spend.cost, spend.unknown) : '';
  const time = tries.length ? fmtDur(wall) : '';
  // Its state, then its cost and time apart by space: the task's totals, which its attempts' lines do not repeat for one attempt.
  const line = html`<span class="tm-state" data-tone=${toneAttr(tone)}>${head}</span>${
    cost ? html`<span class="tm-fig" title=${costTitle || nothing}>${cost}</span>` : nothing
  }${time ? html`<span class="tm-fig">${time}</span>` : nothing}`;
  const rest = [
    planLines(node),
    rerunMeta(rows, node?.rerun),
    stoppedFlowCalls(c),
    whoLine(c, tries),
    launches.length
      ? html`<div class="meta">${launches.length === 1 ? msg('1 agent session running') : msg(str`${launches.length} agent sessions running`)}</div>`
      : nothing,
    spendLine(spend, tries, quotaTip(c, tries)),
    attemptChips(c, tries),
    customLine(tries, d.row_extras ?? []),
    searchFold(tries, onSearch),
    changesFold(tries),
    safetyFold(tries),
    unreadLines(tries),
    d.task_detail_error
      ? html`<div class="meta v-bad">${msg(str`The task_detail callback failed: ${d.task_detail_error ?? ''}`)}</div>`
      : nothing,
    ...launches.map(launchFold),
    ...Object.entries(d)
      .filter(([k]) => !SHOWN_KEYS.has(k))
      .map(([k, v]) => html`<details class="io-fold"><summary>${k}</summary><cae-json-tree .value=${v}></cae-json-tree></details>`),
  ].filter((part) => part !== nothing);
  const more = rest.length > 0;
  // With nothing more about the task, the facts line is no button: it opens nothing.
  const facts = more
    ? html`<button type="button" class="tm-facts tm-toggle" aria-expanded=${open ? 'true' : 'false'} aria-controls="tm-more" @click=${toggle}>
          ${line}<span class="chev" aria-hidden="true">▾</span>
        </button>
        <div class="tm-facts tm-static">${line}</div>`
    : html`<div class="tm-facts">${line}</div>`;
  const top = html`<div class="taskmeta">
      <div class="tm-top ${open && more ? 'open' : ''}">
        <div class="tm-line" title=${`${kindName}\n${key}`}>
          <span class="tm-name">${named ? kindUnit(named) : key.replace(/^python:/, '')}</span>
          ${c.live ? pill({ text: msg('running'), tone: 'running' }) : nothing}
        </div>
        ${facts}
        ${why ? html`<div class="verdict" data-tone=${toneAttr(tone)} title=${why}>${why}</div>` : nothing}
      </div>
      ${more ? html`<div class="tm-more ${open ? 'open' : ''}" id="tm-more">${rest}</div>` : nothing}
    </div>`;
  return { head: top, more };
}

/** What the plan says of the task beyond its name: the locks it holds, its priority and its working directory. */
function planLines(node: PlanNode | undefined) {
  if (!node || (!node.claims?.length && !node.priority && !node.cwd)) return nothing;
  return html`${
    node.claims?.length
      ? html`<div class="meta" title=${locksTip()}>
              ${locksLabel()} ${node.claims.map((text) => pill({ text }))}
            </div>`
      : nothing
  }
    ${node.priority ? html`<div class="meta" title=${priorityTip()}>${priorityText(node.priority)}</div>` : nothing}
    ${node.cwd ? html`<div class="meta" title=${workingDirectoryTip()}>${workingDirectoryText(node.cwd)}</div>` : nothing}`;
}

/** Who ran the task (agent, model, role, identity), and the other models its earlier attempts used; nothing for a task with no agent session. */
function whoLine(c: TaskContext, tries: JournalRow[]) {
  if (!hadSession(c.detail)) return nothing;
  const who = taskWho(c);
  const byTs = c.detail.rows.slice().sort((a, b) => String(a.ts).localeCompare(String(b.ts)));
  const others = [...new Set(byTs.map((r) => r.model).filter((x): x is string => !!x && x !== who.model))];
  const tags = [...whoTags(who), ...identityTags(tries)];
  if (!tags.length && !others.length) return nothing;
  return html`<div class="whos">
    ${tagChips(tags)}
    ${
      others.length
        ? html`<span class="meta">${
            others.length === 1
              ? msg(str`Earlier attempts used model ${others[0] ?? ''}`)
              : msg(str`Earlier attempts used models ${listText(others)}`)
          }</span>`
        : nothing
    }
  </div>`;
}

/** A chip per finished attempt. */
function attemptChips(c: TaskContext, tries: JournalRow[]) {
  if (!tries.length) return nothing;
  const session = hadSession(c.detail);
  const extras = c.detail.row_extras ?? [];
  const one = tries.length === 1;
  return html`<div class="runchips">${attemptNames(tries).map((name, i) => runChip(c, tries[i] as JournalRow, name, session, extras, one))}</div>`;
}

/** What the attempts reported that this version could not read: events it does not know, and usage left out. */
function unreadLines(tries: JournalRow[]) {
  const unread = unreadEvents(tries);
  const unknownUsage = usageUnknownWords(usageUnknown(tries));
  if (!unread && !unknownUsage) return nothing;
  return html`${
    unread
      ? html`<div class="meta unread" title=${msg('Events this contraagent version could not read (unread_events)')}>
              <span aria-hidden="true">◌</span> ${msg(str`Unrecognized events: ${unread}`)}
            </div>`
      : nothing
  }
    ${unknownUsage ? html`<div class="meta unread" title=${unknownUsage.tip}><span aria-hidden="true">◌</span> ${unknownUsage.label}</div>` : nothing}`;
}

/** An agent session running now: its process and key, and under them its plugin, model and role. */
function launchFold(lc: TaskLaunch) {
  return html`<details class="launch">
    <summary>${facts(msg(str`Process ${lc.pid ?? '—'}`), lc.key || '', lc.worker ? msg(str`Worker ${lc.worker}`) : '')}</summary>
    <div class="meta">${facts(msg(str`Plugin ${lc.plugin || msg('none', { id: 'none', desc: 'An empty value' })}`), msg(str`Model ${lc.model || '—'}`), msg(str`Role ${lc.role || msg('none', { id: 'none', desc: 'An empty value' })}`))}</div>
  </details>`;
}

/** The identities the task's attempts authenticated as (each hop's, when a model switch changed it). */
function identityTags(tries: JournalRow[]): TranscriptTag[] {
  const ids = [
    ...new Set(tries.flatMap((r) => [...(r.hops ?? []).map((h) => h.credential), r.credential]).filter((x): x is string => !!x)),
  ];
  if (!ids.length) return [];
  const tip = [msg('Account or API key the coding agent used (credential)'), ...ids.map(credentialTip)].filter(Boolean).join('\n');
  return [{ label: msg('identity'), value: listText(ids.map(credentialLabel)), tip, look: 'quiet' }];
}

/** The queries of the web searches the task's attempts made, in call order; each opens its card in the transcript. */
function searchFold(tries: JournalRow[], onSearch: (query: string, nth: number) => void) {
  const queries = tries.flatMap((r) => r.web_queries ?? []);
  const seen = new Map<string, number>();
  return queries.length
    ? html`<details class="io-fold">
        <summary>${queries.length === 1 ? msg('1 web search') : msg(str`${queries.length} web searches`)}</summary>
        <ol class="meta searches">
          ${queries.map((q) => {
            const nth = seen.get(q) ?? 0;
            seen.set(q, nth + 1);
            return html`<li><button class="qlink jmono" @click=${() => onSearch(q, nth)}>
              ${q}
            </button></li>`;
          })}
        </ol>
      </details>`
    : nothing;
}

/** The files each attempt changed under the task's `changes` patterns (the attempt named when more than one has them); nothing for a task that declares none. */
function changesFold(tries: JournalRow[]) {
  const names = attemptNames(tries);
  const withChanges = tries.filter((r) => r.changes).length;
  const files = tries.flatMap((r, i) => {
    const c = r.changes;
    if (!c) return [];
    const at = withChanges > 1 ? (names[i] ?? '') : '';
    const gone = new Set(c.removed);
    const kept = new Set(c.kept);
    const after = (p: string, kind: ChangeKind): ChangeKind => (gone.has(p) ? 'removed' : kept.has(p) ? 'kept' : kind);
    const of = (paths: string[] | undefined, kind: ChangeKind) => (paths ?? []).map((p) => facts(at, p, changeLabel(after(p, kind))));
    return [...of(c.created, 'created'), ...of(c.modified, 'modified'), ...of(c.deleted, 'deleted')];
  });
  if (!withChanges) return nothing;
  if (!files.length) return html`<div class="meta">${msg('No changed files')}</div>`;
  return html`<details class="io-fold">
    <summary title=${changedFilesTip()}>${changedFiles(files.length)}</summary>
    <ul class="meta searches jmono">${files.map((f) => html`<li>${f}</li>`)}</ul>
  </details>`;
}

/** The safety stops of the task's attempts, one per line (the attempt named when more than one has them); nothing when none had one. */
function safetyFold(tries: JournalRow[]) {
  const names = attemptNames(tries);
  const withStops = tries.filter((r) => r.safety_stops?.length).length;
  if (!withStops) return nothing;
  const lines = tries.flatMap((r, i) => (r.safety_stops ?? []).map((s) => facts(withStops > 1 ? (names[i] ?? '') : '', safetyStopLine(s))));
  return html`<details class="io-fold">
    <summary title=${safetyStopTip()}>${safetyStopCount(lines.length)}</summary>
    <ul class="meta searches">${lines.map((l) => html`<li>${l}</li>`)}</ul>
  </details>`;
}

/** The latest attempt's custom columns (`row_extras`), name and value; each attempt's are in its chip's tooltip. */
function customLine(tries: JournalRow[], extras: readonly string[]) {
  const last = tries[tries.length - 1];
  const values = last ? customValues(last, extras) : [];
  if (!values.length) return nothing;
  const tip = customColumnTip();
  return html`<div class="whos">${tagChips(values.map(([label, value]) => ({ label, value, tip, look: 'quiet' as const })))}</div>`;
}

/**
 * The task's spend over all its attempts (its cost is on the facts line): tokens, then the largest peak
 * context of its attempts (with its share of the context limit, and its state when
 * an attempt passed the warning threshold). Nothing when none was reported.
 */
function spendLine(s: Spend | null, tries: JournalRow[], usage: string) {
  if (!s) return nothing;
  const peak = peakTry(tries);
  const warned = tries.find((r) => r.context_warned);
  if (!totalTokens(s) && !peak && !warned) return nothing;
  // How many tokens in all; which kinds, the API calls and the subscription's usage on demand.
  const tip = [
    msg(
      str`Tokens: ${tokenCount(s.input)} input, ${tokenCount(s.output)} output, ${tokenCount(s.cache_read)} cache read, ${tokenCount(s.cache_creation)} cache write`,
    ),
    s.calls === 1 ? msg('1 API call') : msg(str`${s.calls} API calls`),
    usage,
  ]
    .filter(Boolean)
    .join('\n\n');
  return html`<div class="spend">
    ${totalTokens(s) ? html`<span title=${tip}>${msg(str`Tokens: ${tokenCount(totalTokens(s))}`)}</span>` : nothing}
    ${peak ? html`<span title=${peakContextTip()}>${peakContextLine(peak)}</span>` : nothing}
    ${warned ? html`<span class="tone-text" data-tone="attention" title=${contextWarnedTip()}>${contextWarnedText(warned)}</span>` : nothing}
  </div>`;
}

/** The task's subscription usage, for a tooltip: at its first session start, and the next reading the run took after it ended; '' with none. */
function quotaTip(c: TaskContext, tries: JournalRow[]): string {
  const readings = runReadings(c.journal.length ? c.journal : tries);
  const first = tries[0];
  const last = tries[tries.length - 1];
  const start = first ? tryQuota(first, readings).start : null;
  if (!start || !last) return '';
  const next = tryQuota(last, readings).next;
  return [
    msg(str`Usage at session start: ${readingShort(start)}`),
    readingTip(start),
    ...(next ? ['', msg(str`Usage after this task: ${readingShort(next)}`), readingTip(next)] : []),
  ].join('\n');
}

/** One finished attempt: how it ended, how long, its cost, its safety stops; the rest (when, corrections, model, model switch) in its tooltip. */
function runChip(c: TaskContext, r: JournalRow, name: string, session: boolean, extras: readonly string[], one: boolean) {
  const look = r.stop === 'partial' ? 'part' : r.ok ? 'ok' : 'bad';
  const rows = c.detail.rows;
  const rerun = rerunOf(rows, rows.indexOf(r));
  const played = !!c.replayMarks && !!r.replayed;
  const reason = runRelative(r.reason, c.run);
  const sw = modelSwitch(r.hops, null, r.skipped_hops);
  const safety = r.safety_stops?.length ? safetyStopCount(r.safety_stops.length) : '';
  const tip = [
    msg(str`Ended ${localTime(r.ts, true)}`),
    correctionsOf(r),
    session && r.model ? msg(str`Model ${r.model}`) : '',
    sw ? msg(str`Model switch: ${sw}`) : '',
    peakContextLine(r),
    r.context_warned ? contextWarnedText(r) : '',
    reason,
    r.route || '',
    played ? replayedTip() : '',
    rerun ? rerunLine(rerun) : '',
    billedWords(r.hops ?? [], r.cost_usd, r.cost_unknown).tip,
    ...customValues(r, extras).map(([k, v]) => `${k}: ${v}`),
  ]
    .filter(Boolean)
    .join('\n');
  const cost = billedFact(r.hops ?? [], r.cost_usd, r.cost_unknown);
  // Its facts apart by space; the time and cost of the only attempt are the task's, in the header.
  const parts = [
    name,
    stopLabel(r.stop, r.reason),
    one ? '' : fmtDur(r.wall_s),
    one ? '' : cost,
    safety,
    played ? replayedLabel() : '',
    rerun?.divergence ? divergenceWord() : '',
  ];
  return html`<span class="runchip ${look}" title=${tip}>
    ${mark(r)} ${parts.filter(Boolean).map((p) => html`<span class="rc-f">${p}</span>`)}
  </span>`;
}

/**
 * Why a resume ran the task again, from its latest journal row with a `rerun`: the parts
 * of its fingerprint that changed, and a divergence; the plan's `rerun` before its row
 * arrives. The recorded reason is the tooltip.
 */
function rerunMeta(rows: readonly JournalRow[], planned: string | undefined) {
  const i = rows.map((r) => !!r.rerun).lastIndexOf(true);
  const r = i >= 0 ? rerunOf(rows, i) : planned ? { text: planned, changed: [], divergence: planned.startsWith('divergence') } : null;
  if (!r) return nothing;
  return html`<div class="meta rerun" title=${r.text}>${rerunLine(r)}${
    r.divergence
      ? html` <span class="divergence" title=${divergenceTip()}>${pill({ text: divergenceWord(), tone: 'attention' })}</span>`
      : nothing
  }</div>`;
}

/** The flow calls this task's failure stopped (`FlowCallNode.raised_by`), each with where: "This failure stopped review_loop at flow.py:42". */
function stoppedFlowCalls(c: TaskContext) {
  const calls = (c.plan?.flow_calls ?? []).filter((f) => f.raised_by === c.detail.key);
  if (!calls.length) return nothing;
  return html`${calls.map((f) => html`<div class="meta stopped" title=${f.error ?? ''}>${stoppedAt(f, c.run)}</div>`)}`;
}
