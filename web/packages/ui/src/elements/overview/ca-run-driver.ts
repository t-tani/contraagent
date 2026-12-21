import { result, runActivity, runIdOf, type HostSummary, type Plan, type Procs, type RunSummary } from '@contraagent/api';
import { localized, msg, str } from '@lit/localize';
import { LitElement, css, html, nothing } from 'lit';
import { customElement, property } from 'lit/decorators.js';
import { starts } from '@contraagent/elements';
import { facts, localTime, sentence } from '../../words/format.js';
import { endedWords } from '../../words/run-line.js';
import { hostFact, lastReport, noReportLabel } from '../../words/hosts.js';
import { preflightLabel, preflightStoppedCause, preflightStoppedTitle, preflightTip } from '../../words/preflight.js';
import { preflightRows } from '../../adapters/preflight.js';
import { toneAttr, type Tone } from '@contraagent/elements';
import { base, factStyles } from '@contraagent/elements/styles';
import '@contraagent/elements/count/define';

/** The mark of how a run ended (■ for a run with no tasks). */
const MARK: Record<Tone, string> = { failed: '✕', attention: '◌', done: '✓', running: '', muted: '■', neutral: '■' };

/**
 * The run's own process: running (pid, run group, how many tasks at once,
 * command line), or not running, and then how it finished: with errors, or with
 * tasks not done (from `plan`). On a hub, a run whose host stopped reporting
 * (`summary.unresponsive`) is neither: no report from its host, since `host.last_seen`.
 * Under it, the models the run's preflight found available, replaced or not
 * available (`plan.preflight`); a run its preflight ended names the kinds that did it.
 * `compact` sets it in a narrow cell: the mark beside the state's words, when
 * it started or ended under them, then the preflight, for a page that shows
 * the limit of tasks at once and the command line beside it.
 *
 * @slot - compact, beside when the run started or ended: a control of the page's (the overview's button that copies the command line)
 */
@customElement('ca-run-driver')
@localized()
export class CaRunDriver extends LitElement {
  static override styles = [
    base,
    factStyles,
    css`
      :host { display: block; }
      .drv { display: flex; gap: 14px; align-items: flex-start; }
      .drv-body { min-width: 0; }
      .drv-ic { width: 40px; height: 40px; border-radius: var(--radius-lg); flex: none; display: grid; place-items: center; font-size: var(--font-size-lg);
        background: var(--raise); color: var(--text-muted); }
      .drv.on .drv-ic { background: var(--status-running-bg); }
      /* how a run ended: the mark's shape and the title's words carry it; the colour only where a status applies */
      .drv-ic[data-tone] { color: var(--tone); font-weight: 700; }
      .drv-ic[data-tone='failed'], .drv-ic[data-tone='attention'] { background: var(--tone-bg); }
      .drv.on .drv-ic .spin { width: 18px; height: 18px; }
      /* the state of the run is the headline of its page: the largest words on it, in the text's colour (the mark carries the status) */
      .drv-t { font-size: var(--font-size-xl); font-weight: 650; line-height: 1.25; letter-spacing: -0.015em; text-wrap: balance; }
      .drv-up { font-family: var(--mono); font-size: var(--font-size-xs); color: var(--status-running); margin-left: 6px; font-weight: 400; }
      .drv-cmd { margin-top: 8px; }
      .drv-cmd summary { cursor: pointer; font-size: var(--font-size-xs); color: var(--text-muted); }
      .pf { margin-top: 10px; font-size: var(--font-size-xs); }
      .pf-h { color: var(--text-muted); font-size: var(--font-size-xs); margin-bottom: 4px; }
      /* a label, then its fact: one row each, the facts in one column */
      .pf-rows { display: grid; grid-template-columns: max-content minmax(0, 1fr); gap: 3px 12px; margin: 0; }
      .pf-rows dt { color: var(--text-muted); }
      .pf-rows dt[data-tone] { color: var(--tone); }
      .pf-rows dd { margin: 0; color: var(--text-2); overflow-wrap: anywhere; }
      .drv-cmd code { display: block; margin-top: 4px; white-space: pre-wrap; word-break: break-all; color: var(--text-2); max-height: 120px; overflow: auto; }
      /* the line of when it started or ended, and beside it what the page slots in */
      .drv-sub { display: flex; flex-wrap: wrap; align-items: center; gap: 2px 10px; min-width: 0; }
      /* compact: two lines, the mark and the state's words, then the time and what the page slots in beside it; then the preflight */
      :host([compact]) .drv { gap: 8px; }
      :host([compact]) .drv-ic { width: auto; min-width: 1em; height: calc(var(--font-size-lg) * 1.35); font-size: var(--font-size-lg); border-radius: 0; background: none; }
      :host([compact]) .drv.on .drv-ic .spin { width: 12px; height: 12px; }
      :host([compact]) .drv-body { display: flex; flex-direction: column; align-items: flex-start; gap: 1px; min-width: 0; }
      :host([compact]) .drv-t { font-size: var(--font-size-lg); line-height: 1.35; letter-spacing: 0; }
      :host([compact]) .drv-sub .meta { font-family: var(--mono); font-variant-numeric: tabular-nums; }
      :host([compact]) :is(.drv-facts, .pf) { margin: 0; }
      :host([compact]) .pf { margin-top: 4px; }
      :host([compact]) .pf { display: flex; flex-wrap: wrap; align-items: baseline; gap: 2px 8px; }
      :host([compact]) .pf-h { margin: 0; }
      :host([compact]) .pf-rows { display: flex; flex-wrap: wrap; align-items: baseline; gap: 2px 6px; }
      :host([compact]) .pf-rows dd + dt { margin-inline-start: 8px; }
    `,
  ];

  @property({ attribute: false }) procs: Procs | null = null;
  @property({ attribute: false }) summary: RunSummary | undefined;
  @property({ attribute: false }) plan: Plan = { nodes: [], groups: [] };
  /** The run's host (a hub): when it last reported. */
  @property({ attribute: false }) host: HostSummary | undefined;
  /** One line that wraps, for a strip at the top of a page. */
  @property({ type: Boolean, reflect: true }) compact = false;

  /**
   * How a run that is not running ended, as its title: everything scheduled ran
   * (finished), with or without failed or not-started tasks, or some tasks never got their turn (stopped).
   */
  private stateTitle(): [text: string, tone: Tone] {
    if (this.plan.preflight?.stopped?.length) return [preflightStoppedTitle(), 'failed'];
    if (!this.plan.nodes.length) return [msg('Not running'), 'neutral'];
    const r = result(this.plan);
    if (r.failed) return [r.failed === 1 ? msg('Finished with 1 task failed') : msg(str`Finished with ${r.failed} tasks failed`), 'failed'];
    if (r.left)
      return [r.left === 1 ? msg('Finished with 1 task not done') : msg(str`Finished with ${r.left} tasks not done`), 'attention'];
    if (r.notStarted)
      return [
        r.notStarted === 1 ? msg('Finished with 1 task not started') : msg(str`Finished with ${r.notStarted} tasks not started`),
        'attention',
      ];
    return [msg('Finished'), 'done'];
  }

  override render() {
    const p = this.procs;
    return p?.alive ? this.running(p) : this.ended();
  }

  /** A run not running: how it ended (or, its host silent, that nothing is known), its facts and its preflight. */
  private ended() {
    const r = this.summary;
    // Its host stopped reporting (a hub): not known to run, not known to have ended.
    const quiet = runActivity(r) === 'unresponsive';
    const [title, tone]: [string, Tone] = quiet ? [sentence(noReportLabel()), 'attention'] : this.stateTitle();
    // Compact, over the run's figures and problems: what the reader needs of how it ended, in a few words (its counts are
    // the figures'), and when it ended.
    if (this.compact && !quiet && !this.plan.preflight?.stopped?.length && this.plan.nodes.length) {
      return html`<div class="drv off">
        <div class="drv-ic" data-tone=${toneAttr(tone)} aria-hidden="true">${MARK[tone]}</div>
        <div class="drv-body"><div class="drv-t" title=${title}>${endedWords(this.plan)}</div>
          <div class="drv-sub"><span class="meta">${r?.last_ts ? localTime(r.last_ts, true) : ''}</span><slot></slot></div>${this.preflight()}</div>
      </div>`;
    }
    return html`<div class="drv off">
        <div class="drv-ic" data-tone=${toneAttr(tone)} aria-hidden="true">${MARK[tone]}</div>
        <div class="drv-body">
          <div class="drv-t">${title}</div>
          <div class="drv-sub"><span class="meta">${facts(
            this.plan.preflight?.stopped?.length ? preflightStoppedCause(this.plan.preflight.stopped) : '',
            quiet ? lastReport(this.host) : '',
            lastActivity(r, quiet),
            // How long it took is in the header's run line; a run group named as the run is no fact of its own.
            r?.run_group && r.run_group !== runIdOf(r) ? msg(str`Run group ${r.run_group}`) : '',
            quiet ? hostFact(r?.host_id ?? '') : '',
          )}</span><slot></slot></div>
          ${this.preflight()}
        </div>
      </div>`;
  }

  /** A running run's process: how long it has run, its facts, its preflight and its command line. */
  private running(p: Procs) {
    const r = this.summary;
    const started = Date.parse(p.started_at);
    const since = starts.at(`drv:${p.pid ?? ''}`, Number.isNaN(started) ? 1 : (Date.now() - started) / 1000);
    // Compact, beside the run's figures: the limit of tasks at once is a figure of its own, and the command line a button.
    const rows: [string, string | number][] = [
      [msg('PID'), p.pid ?? '—'],
      ...(r && p.run_group === runIdOf(r) ? [] : [[msg('Run group'), p.run_group] as [string, string]]),
      ...(this.compact ? [] : [[msg('Running at once (limit)'), p.max_workers || '—'] as [string, string | number]]),
      [msg('Started'), localTime(p.started_at, true)],
    ];
    // Compact: the state in a word and when it started; its time is a figure beside it, its process in the process tab.
    if (this.compact) {
      return html`<div class="drv on">
        <div class="drv-ic"><span class="spin"></span></div>
        <div class="drv-body"><div class="drv-t">${msg('Running')}</div>
          <div class="drv-sub"><span class="meta">${msg(str`Started ${localTime(p.started_at, true)}`)}</span><slot></slot></div>${this.preflight()}</div>
      </div>`;
    }
    return html`<div class="drv on">
      <div class="drv-ic"><span class="spin"></span></div>
      <div class="drv-body">
        <div class="drv-t">${msg('Running')} <cae-elapsed class="drv-up" .since=${since}></cae-elapsed></div>
        <div class="drv-facts">${rows.map(([k, v]) => html`<span><i>${k}</i>${v}</span>`)}</div>
        ${this.preflight()}
        ${this.compact ? nothing : html`<details class="drv-cmd"><summary>${msg('Command line')}</summary><code>${p.argv.join(' ')}</code></details>`}
      </div>
    </div>`;
  }

  /** The preflight's rows under their label; nothing for a run with no preflight. */
  private preflight() {
    const pf = this.plan.preflight;
    const rows = preflightRows(pf);
    if (!pf || !rows.length) return nothing;
    return html`<div class="pf">
      <div class="pf-h" title=${preflightTip(pf.policy)}>${preflightLabel()}</div>
      <dl class="pf-rows">
        ${rows.map(
          (r) => html`<dt data-tone=${toneAttr(r.tone)} title=${r.tip || nothing}>${r.label}</dt><dd class="jmono">${r.text}</dd>`,
        )}
      </dl>
    </div>`;
  }
}

/** When a run was last active: when it ended, or, while its host is silent (`quiet`), its last activity. */
function lastActivity(r: RunSummary | undefined, quiet: boolean): string {
  if (!r?.last_ts) return msg('No activity');
  const at = localTime(r.last_ts, true);
  return quiet ? msg(str`Last activity ${at}`) : msg(str`Ended ${at}`);
}

declare global {
  interface HTMLElementTagNameMap {
    'ca-run-driver': CaRunDriver;
  }
}
