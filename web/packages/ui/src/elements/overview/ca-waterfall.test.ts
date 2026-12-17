// @vitest-environment happy-dom
// The timeline of the overview: the kinds' rows, the tasks with something to report
// under them and the quiet ones folded in, a phrase beside a task's bars, a task's
// name that opens it, and a problem's row shown on demand.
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

  it('shows the tasks with something to report under their kind, the quiet ones folded into it, and a phrase beside each', async () => {
    const el = await waterfall({ journal, plan, marks: new Map([['b', { n: 1, tone: 'failed' as const }]]) });
    const root = el.shadowRoot!;
    // A kind's row: its mark (hidden from screen readers), its name and its tasks finished of all.
    const kinds = [...root.querySelectorAll('.row.k .nm')].map((n) =>
      [...n.querySelectorAll('span:not([aria-hidden])')].map(text).join(' '),
    );
    expect(kinds).toEqual(['prep 1/2', 'sum 2/2']);
    expect(rows(el)).toEqual(['b', 'c']);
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
    // The folded tasks' bars are drawn on their kind's row.
    expect(root.querySelectorAll('.row.k')[0]!.querySelectorAll('.tr .bar:not(.span)')).toHaveLength(1);
  });

  it('unfolds a kind on a click of its row, a button that says whether it is open', async () => {
    const el = await waterfall({ journal, plan });
    const toggle = el.shadowRoot!.querySelectorAll<HTMLButtonElement>('.row.k button.fold')[1]!;
    expect(toggle.getAttribute('aria-expanded')).toBe('false');
    toggle.click();
    await el.updateComplete;
    expect(rows(el)).toEqual(['b', 'c', 'd']);
    expect(toggle.getAttribute('aria-expanded')).toBe('true');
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

  it('while live: a line at now, and a task ready to start says the run runs as many at once as it may', async () => {
    const live = {
      nodes: [node('a', 'k', 'done'), node('b', 'k', 'running', ['a']), node('w', 'k', 'pending', ['a'])],
      groups: [],
    } as unknown as Plan;
    const procs = { alive: true, launches: [{ key: 'b', age_s: 1 }], python_tasks: [], max_workers: 1 } as unknown as Procs;
    const el = await waterfall({ journal: [row('a', 'k', 1)], plan: live, procs, live: true });
    const root = el.shadowRoot!;
    expect(root.querySelector('.nowl')).not.toBeNull();
    expect(text(root.querySelector('.row.t[data-key="w"] .note'))).toBe('1 of 1 running at once');
    expect(root.querySelector('.row.t[data-key="w"] .bar.wait')).not.toBeNull();
    // A running task's bar says it runs; its status is for a screen reader.
    expect(text(root.querySelector('.row.t[data-key="b"] .nm .sr'))).toBe('running');
    // Under the tasks, on their axis, the tasks running at once against the run's limit, the one waiting for it.
    const strip = root.querySelector('ca-concurrency')!;
    expect(strip.start).toBe(T0 - 1000);
    expect(strip.load?.lanes.map((l) => [l.kind, l.limit, l.peak])).toEqual([[null, 1, 1]]);
  });

  it('names a mark of the axis by how long after the start it is, in the unit of its step', () => {
    expect([0, 2000, 4000, 58e3].map((ms) => sinceStart(ms, 2000))).toEqual(['0s', '2s', '4s', '58s']);
    expect(sinceStart(1500, 500)).toBe('1.5s');
    expect([120e3, 1800e3].map((ms) => sinceStart(ms, 60e3))).toEqual(['2m', '30m']);
    expect(sinceStart(5400e3, 1800e3)).toBe('1h 30m');
  });
});
