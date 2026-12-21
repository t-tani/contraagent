// @vitest-environment happy-dom
// The timeline of the overview: the kinds' rows, the tasks with something to report
// under them and the quiet ones folded in, a phrase beside a task's bars, a task's
// name that opens it, a problem's row shown on demand, the task open beside it, what
// a running task runs on, and the line at the moment read under it.
import type { JournalRow, Plan, Procs } from '@contraagent/api';
import { afterEach, describe, expect, it } from 'vitest';
import './ca-waterfall.js';
import { sinceStart, type CaWaterfall } from './ca-waterfall.js';

const T0 = Date.parse('2026-10-14T00:00:00Z');
const iso = (s: number) => new Date(T0 + s * 1000).toISOString();
const row = (key: string, kind: string, end: number, extra: Partial<JournalRow> = {}): JournalRow => ({
  ts: iso(end),
  key,
  kind,
  unit: key,
  stop: 'completed',
  ok: true,
  reason: '',
  wall_s: 2,
  cost_usd: 0.01,
  hops: [],
  ...extra,
});
const node = (key: string, kind: string, state: string, after: string[] = []) => ({ key, kind, unit: key, state, after, ts: iso(0) });

async function waterfall(props: Partial<CaWaterfall>): Promise<CaWaterfall> {
  const el = document.createElement('ca-waterfall');
  Object.assign(el, props);
  document.body.append(el);
  await el.updateComplete;
  return el;
}

const text = (e: Element | null | undefined): string => (e?.textContent ?? '').replace(/\s+/g, ' ').trim();
const rows = (el: CaWaterfall) => [...el.shadowRoot!.querySelectorAll('.row.t')].map((r) => (r as HTMLElement).dataset['key']);

afterEach(() => document.body.replaceChildren());

describe('ca-waterfall', () => {
  const plan = {
    nodes: [node('a', 'prep', 'done'), node('b', 'prep', 'failed'), node('c', 'sum', 'done'), node('d', 'sum', 'done')],
    groups: [],
  } as unknown as Plan;
  const journal = [
    row('a', 'prep', 2),
    row('b', 'prep', 3, { ok: false, stop: 'error', reason: "ValueError: b's input is malformed" }),
    row('c', 'sum', 6, { ok: false, stop: 'error', reason: 'tool crashed' }),
    row('c', 'sum', 9, { attempt: 1 }),
    row('d', 'sum', 8),
  ];

  it('shows every task under its kind, and a phrase beside each', async () => {
    const el = await waterfall({ journal, plan, marks: new Map([['b', { n: 1, tone: 'failed' as const }]]) });
    const root = el.shadowRoot!;
    // A kind's row: its mark (hidden from screen readers), its name and its tasks finished of all.
    const kinds = [...root.querySelectorAll('.row.k .nm')].map((n) =>
      [...n.querySelectorAll('span:not([aria-hidden])')].map(text).join(' '),
    );
    expect(kinds).toEqual(['prep 1/2', 'sum 2/2']);
    expect(rows(el)).toEqual(['a', 'b', 'c', 'd']);
    // A listed problem's row says its status, the list why; any other phrase is short, its detail in its tooltip.
    const notes = [...root.querySelectorAll('.row.t .note')];
    expect(notes.map(text)).toEqual(['Failed 1 → done']);
    expect(notes[0]!.getAttribute('title')).toBe('1 failed attempt: tool crashed');
    expect(text(root.querySelector('.row.t[data-key="b"] .no [aria-hidden]'))).toBe('1');
    expect(text(root.querySelector('.row.t[data-key="b"] .jstop'))).toBe('failed');
    // A problem with no number shown: its status alone.
    const plain = await waterfall({ journal, plan, marks: new Map([['b', { n: 0, tone: 'failed' as const }]]) });
    expect(plain.shadowRoot!.querySelector('.row.t[data-key="b"] .no')).toBeNull();
    expect(plain.shadowRoot!.querySelector('.row.t[data-key="b"] .note')).toBeNull();
    // The axis counts from the run's start; the time of day is a mark's tooltip.
    const first = root.querySelector<HTMLElement>('.ax span.first')!;
    expect(text(first)).toBe('0s');
    expect(first.title).toMatch(/^\d\d:\d\d:\d\d$/);
    // Who executes a kind is its tooltip's, no sign on the row.
    expect(root.querySelector('.row.k .k-ic')).toBeNull();
    expect(root.querySelector<HTMLElement>('.row.k button.fold')!.title).toMatch(/^Agent task\n/);
    // No task is folded into its kind's row: its row has its span alone.
    expect(root.querySelectorAll('.row.k')[0]!.querySelectorAll('.tr .bar:not(.span)')).toHaveLength(0);
  });

  it('folds a kind on a click of its row, a button that says whether it is open; a kind of many tasks starts folded', async () => {
    const el = await waterfall({ journal, plan, run: 'fold-on-click' });
    const toggle = el.shadowRoot!.querySelectorAll<HTMLButtonElement>('.row.k button.fold')[1]!;
    expect(toggle.getAttribute('aria-expanded')).toBe('true');
    toggle.click();
    await el.updateComplete;
    // the quiet task folds into its kind's row; the one with something to report stays
    expect(rows(el)).toEqual(['a', 'b', 'c']);
    expect(toggle.getAttribute('aria-expanded')).toBe('false');
    toggle.click();
    await el.updateComplete;
    expect(rows(el)).toEqual(['a', 'b', 'c', 'd']);
    // Thirteen tasks of one kind, all done at once: folded into the kind's row until the reader opens it.
    const many = Array.from({ length: 13 }, (_, i) => `m${i}`);
    const big = await waterfall({
      run: 'fold-many',
      journal: many.map((k) => row(k, 'many', 2)),
      plan: { nodes: many.map((k) => node(k, 'many', 'done')), groups: [] } as unknown as Plan,
    });
    expect(rows(big)).toEqual([]);
    expect(big.shadowRoot!.querySelector('.row.k button.fold')?.getAttribute('aria-expanded')).toBe('false');
  });

  it('opens a task from its name, a button', async () => {
    const el = await waterfall({ journal, plan });
    const sent: unknown[] = [];
    el.addEventListener('ca-open-task', (e) => sent.push((e as CustomEvent).detail));
    el.shadowRoot!.querySelector<HTMLButtonElement>('.row.t[data-key="c"] button.task')!.click();
    expect(sent).toEqual([{ key: 'c' }]);
  });

  it('shows a quiet task’s row when asked to, and gives its name the focus', async () => {
    const el = await waterfall({ journal, plan });
    await el.reveal('d');
    expect(rows(el)).toContain('d');
    expect(el.shadowRoot!.activeElement?.closest('.row')?.getAttribute('data-key')).toBe('d');
    expect(el.shadowRoot!.querySelector('.row.hit')?.getAttribute('data-key')).toBe('d');
  });

  it('marks the row of the task open beside it, and shows it though its kind is folded', async () => {
    const el = await waterfall({ journal, plan, run: 'fold-open-task' });
    const root = el.shadowRoot!;
    // `a` is done at once: a quiet task, folded into its kind once the kind is folded, but then the task open beside the timeline.
    root.querySelectorAll<HTMLButtonElement>('.row.k button.fold')[0]!.click();
    await el.updateComplete;
    expect(rows(el)).toEqual(['b', 'c', 'd']);
    el.taskKey = 'a';
    await el.updateComplete;
    expect(rows(el)).toEqual(['a', 'b', 'c', 'd']);
    expect([...root.querySelectorAll('.row.cur')].map((r) => (r as HTMLElement).dataset['key'])).toEqual(['a']);
    expect(root.querySelector('.row.cur button.task')?.getAttribute('aria-current')).toBe('true');
    expect(root.querySelectorAll('button.task[aria-current]')).toHaveLength(1);
    // Its bar is its row's, no longer its kind's.
    expect(root.querySelectorAll('.row.k')[0]!.querySelectorAll('.tr .bar:not(.span)')).toHaveLength(0);
    el.taskKey = null;
    await el.updateComplete;
    expect(rows(el)).toEqual(['b', 'c', 'd']);
    expect(root.querySelector('.row.cur')).toBeNull();
  });

  it('draws a model switch as its failed hops, a gap, then its last hop; a Python task’s bar apart from an agent task’s', async () => {
    const hops = [
      { model: 'primary', stop: 'rate_limited', wall_s: 1 },
      { model: 'fallback', stop: 'completed', wall_s: 3 },
    ];
    const sw = { nodes: [node('s', 'sum', 'done'), node('p', 'prep', 'done')], groups: [] } as unknown as Plan;
    const el = await waterfall({
      journal: [row('s', 'sum', 4, { wall_s: 4, hops }), row('p', 'prep', 5, { executor: 'python', wall_s: 1 })],
      plan: sw,
    });
    const bar = el.shadowRoot!.querySelector<HTMLElement>('.row.t[data-key="s"] .bar.sw')!;
    expect([...bar.children].map((c) => c.className)).toEqual(['hop', 'last']);
    expect((bar.children[0] as HTMLElement).style.flexBasis).toBe('calc(25.0% - 1px)');
    // The Python task's bar is of its own class, which draws it thinner.
    await el.reveal('p');
    expect(el.shadowRoot!.querySelector('.row.t[data-key="p"] .bar')?.classList.contains('py')).toBe(true);
  });

  it('while live: a line at now, and a task ready to start says the run runs as many at once as it may', async () => {
    const live = {
      nodes: [node('a', 'k', 'done'), node('b', 'k', 'running', ['a']), node('w', 'k', 'pending', ['a'])],
      groups: [],
    } as unknown as Plan;
    const procs = {
      alive: true,
      launches: [{ key: 'b', age_s: 1, model: 'opus', worker: 'gpu' }],
      python_tasks: [],
      max_workers: 1,
    } as unknown as Procs;
    const el = await waterfall({ journal: [row('a', 'k', 1)], plan: live, procs, live: true });
    const root = el.shadowRoot!;
    expect(root.querySelector('.nowl')).not.toBeNull();
    expect(text(root.querySelector('.row.t[data-key="w"] .note'))).toBe('1 of 1 running at once');
    expect(root.querySelector('.row.t[data-key="w"] .bar.wait')).not.toBeNull();
    // A running task's bar says it runs; its status is for a screen reader.
    expect(text(root.querySelector('.row.t[data-key="b"] .nm .sr'))).toBe('running');
    // Beside its bar, the model it runs on, the worker and how long it has run; its time is not in the column yet.
    expect([...root.querySelectorAll('.row.t[data-key="b"] .note.live .f')].map(text)).toEqual([
      'opus',
      'Worker gpu',
      expect.stringMatching(/s$/),
    ]);
    expect(root.querySelector('.row.t[data-key="b"] .note.live cae-elapsed')).not.toBeNull();
    expect(text(root.querySelector('.row.t[data-key="b"] .vals'))).toBe('');
    // Under the tasks, on their axis, the tasks running at once against the run's limit, the one waiting for it.
    const strip = root.querySelector('ca-concurrency')!;
    expect(strip.start).toBe(T0 - 1000);
    expect(strip.load?.lanes.map((l) => [l.kind, l.limit, l.peak])).toEqual([[null, 1, 1]]);
    // The line at now, its time in a pill at its top.
    expect(text(root.querySelector('.ax .now'))).toMatch(/^Now \d/);
  });

  it('draws the moment read on the tasks running at once as a line through every row, its time at its top', async () => {
    const el = await waterfall({ journal, plan });
    const root = el.shadowRoot!;
    expect(root.querySelector('.guide')).toBeNull();
    const strip = root.querySelector('ca-concurrency')!;
    strip.dispatchEvent(new CustomEvent('ca-moment', { detail: { at: T0 + 4500 } }));
    await el.updateComplete;
    // The axis runs from the first try's start, 0s, to the last end, 9s.
    expect(text(root.querySelector('.guide b'))).toBe('4.5s');
    expect(root.querySelector<HTMLElement>('.guide')!.style.getPropertyValue('--g')).toBe('0.5000');
    strip.dispatchEvent(new CustomEvent('ca-moment', { detail: { at: null } }));
    await el.updateComplete;
    expect(root.querySelector('.guide')).toBeNull();
  });

  it('names a mark of the axis by how long after the start it is, in the unit of its step', () => {
    expect([0, 2000, 4000, 58e3].map((ms) => sinceStart(ms, 2000))).toEqual(['0s', '2s', '4s', '58s']);
    expect(sinceStart(1500, 500)).toBe('1.5s');
    expect([120e3, 1800e3].map((ms) => sinceStart(ms, 60e3))).toEqual(['2m', '30m']);
    expect(sinceStart(5400e3, 1800e3)).toBe('1h 30m');
  });
});
