// @vitest-environment happy-dom
// The overview's order: the run's state and its figures, the problems numbered as
// their rows in the timeline, the first failure's case open, the tasks that
// recovered in one line; then the timeline, or the pipeline graph in its place.
import { emptyRunState, type Info, type JournalRow, type MonitorClient, type Procs, type RunState } from '@contraagent/api';
import { afterEach, describe, expect, it, vi } from 'vitest';
import './ca-overview.js';

const INFO = { title: 'contraagent', panels: [], api_version: '0' } as unknown as Info;

const row = (key: string, ok: boolean, extra: Partial<JournalRow> = {}): JournalRow => ({
  ts: '2026-10-14T00:00:05+00:00',
  key,
  kind: 'k',
  unit: key,
  stop: ok ? 'completed' : 'error',
  ok,
  reason: ok ? '' : 'boom',
  wall_s: 2,
  ...extra,
});

function procs(running: number, maxWorkers: number | null = 4): Procs {
  return {
    run: 'r',
    alive: true,
    pid: 1,
    argv: ['python', 'flow.py', '--units', 'a b'],
    started_at: '2026-10-14T00:00:00+00:00',
    max_workers: maxWorkers,
    run_group: 'r',
    tree: [],
    python_tasks: [],
    launches: Array.from({ length: running }, (_, i) => ({
      key: `k-${i}`,
      kind: 'k',
      unit: `u${i}`,
      pid: 10 + i,
      age_s: 3,
      plugin: '',
      model: 'm',
      role: '',
      cmd: '',
    })),
  } as unknown as Procs;
}

async function overview(state: Partial<RunState>, more: Record<string, unknown> = {}): Promise<ShadowRoot> {
  const el = document.createElement('ca-overview');
  Object.assign(el, { state: { ...emptyRunState(), ...state }, info: INFO, run: 'r', ...more });
  document.body.append(el);
  await el.updateComplete;
  return el.shadowRoot!;
}

const text = (e: Element | null | undefined): string => (e?.textContent ?? '').replace(/\s+/g, ' ').trim();
const went = (root: ShadowRoot): unknown[] => {
  const out: unknown[] = [];
  root.host.addEventListener('ca-navigate', (e) => out.push((e as CustomEvent).detail));
  return out;
};

afterEach(() => document.body.replaceChildren());

describe('ca-overview', () => {
  it('heads the page with the run and its figures, then the problems, then the timeline', async () => {
    const root = await overview({ journal: [row('a', false), row('b', true)], procs: { ...procs(0), alive: false } });
    const order = [...root.querySelectorAll('.ov > *')].map((e) => e.className.split(' ')[0]);
    expect(order).toEqual(['head', 'probs', 'flow']);
    expect(root.querySelector('.head ca-run-driver')?.hasAttribute('compact')).toBe(true);
    expect([...root.querySelectorAll('.figs dt')].map(text)).toEqual(['Progress', 'Agent sessions']);
    expect(text(root.querySelector('.figs .fig dd'))).toContain('1/2 done');
    expect(root.querySelector('.flow ca-waterfall')).not.toBeNull();
    expect(root.querySelector('ca-pipeline-graph')).toBeNull();
  });

  it('numbers the problems as the timeline numbers their rows, and opens the first failure as its case', async () => {
    const root = await overview({ journal: [row('a', false), row('b', false, { reason: 'second' })] });
    const lines = [...root.querySelectorAll('.prob')];
    expect(lines.map((l) => text(l.querySelector('button.no')))).toEqual(['1', '2']);
    expect(lines.map((l) => l.querySelector('button.line')?.getAttribute('aria-expanded'))).toEqual(['true', 'false']);
    expect(lines[0]!.querySelector('.case .cause')?.textContent).toBe('boom');
    expect(lines[1]!.querySelector('.case')).toBeNull();
    const marks = root.querySelector('ca-waterfall')!.marks;
    expect([...marks.entries()].map(([k, m]) => [k, m.n])).toEqual([
      ['a', 1],
      ['b', 2],
    ]);
    // A line opens and closes its case; the number leads to the row.
    lines[1]!.querySelector<HTMLButtonElement>('button.line')!.click();
    await (root.host as HTMLElement & { updateComplete: Promise<unknown> }).updateComplete;
    expect(root.querySelectorAll('.case')).toHaveLength(2);
  });

  it('names in a failure’s case the flow call it stopped, its files not written and the later tasks it kept from starting', async () => {
    const plan = {
      nodes: [
        { key: 'a', kind: 'k', unit: 'a', state: 'failed', after: [] },
        { key: 'c', kind: 'later', unit: 'c', state: 'blocked', after: ['a'] },
      ],
      groups: [],
      flow_calls: [
        {
          id: '0',
          parent: null,
          function: 'm.review_loop',
          flow: [],
          state: 'raised',
          raised_by: 'a',
          raised_at: { function: 'm.review_loop', file: 'flow.py', line: 42 },
        },
      ],
    } as unknown as RunState['plan'];
    const outputs = {
      contracts: [{ key: 'a', kind: 'k', unit: 'a', outputs: [{ path: 'out/a.json', status: 'failed' }] }],
      tally: { valid: 0, invalid: 0, refused: 0, pending: 0, failed: 1, running: 0 },
    } as unknown as RunState['outputs'];
    const root = await overview({ journal: [row('a', false)], plan, outputs });
    expect([...root.querySelectorAll('.case li')].map(text)).toEqual([
      'This failure stopped review_loop at flow.py:42',
      'out/a.json | not written (task failed)',
      '1 later task not started later · c',
    ]);
    expect(text(root.querySelector('.figs .fig:nth-child(2) dd'))).toBe('0/1 passed | not written (task failed) 1');
  });

  it('quotes a Python task’s source in its case, and an agent task’s last words', async () => {
    const client = {
      task: vi.fn((_run: string, key: string) =>
        Promise.resolve(
          key === 'py'
            ? {
                key,
                definition: {
                  kind: 'k',
                  file: 'tasks.py',
                  line: 12,
                  files: [{ path: 'tasks.py', part: 'source', text: 'def k():\n    raise ValueError("x")' }],
                },
                stream: null,
              }
            : { key, definition: null, stream: key },
        ),
      ),
      stream: vi.fn(() =>
        Promise.resolve({
          events: [
            { type: 'launch', argv: ['stub'] },
            { type: 'message_update', ev: 'text_delta', delta: 'The file is gone.\n' },
          ],
          total: 2,
          behind: 0,
        }),
      ),
    } as unknown as MonitorClient;
    const py = await overview({ journal: [row('py', false, { executor: 'python' })] }, { client });
    await vi.waitFor(() => expect(py.querySelector('.case cae-code')).not.toBeNull());
    const code = py.querySelector('.case cae-code') as HTMLElement & { code: string; start: number };
    expect([code.code, code.start]).toEqual(['def k():\n    raise ValueError("x")', 12]);
    document.body.replaceChildren();
    const agent = await overview({ journal: [row('ag', false)] }, { client });
    await vi.waitFor(() => expect(text(agent.querySelector('.case blockquote'))).toBe('The file is gone.'));
  });

  it('shows the first problems of a run with many, and leads to the rest in the history', async () => {
    const root = await overview({ journal: Array.from({ length: 8 }, (_, i) => row(`t${i}`, false)) });
    expect(root.querySelectorAll('.prob')).toHaveLength(5);
    const more = root.querySelector<HTMLAnchorElement>('.probs .more a')!;
    expect(more.textContent?.trim()).toBe('3 more in history');
    const nav = went(root);
    more.click();
    expect(nav).toEqual([{ tab: 'journal', stop: 'bad' }]);
  });

  it('folds the tasks that recovered into one line that leads to them in the history, and lists no problem for them', async () => {
    const root = await overview({ journal: [row('a', false), { ...row('a', true), attempt: 1 }] });
    expect(root.querySelector('.prob')).toBeNull();
    const rec = root.querySelector('.probs .rec[role="group"]')!;
    expect(text(rec)).toBe('✓ 1 done after retrying');
    const nav = went(root);
    rec.querySelector('a')!.click();
    expect(nav).toEqual([{ tab: 'journal', stop: 'retried' }]);
  });

  it('a clean run takes no line for problems', async () => {
    const root = await overview({ journal: [row('a', true)] });
    expect(root.querySelector('.probs')).toBeNull();
  });

  it('while live: the tasks running of the most at once, and the command line to copy', async () => {
    const root = await overview({ journal: [row('a', true)], procs: procs(3) }, { summary: { run: 'r', running: true } });
    const slots = [...root.querySelectorAll('.fig')].find((f) => text(f.querySelector('dt')) === 'Running at once');
    expect(text(slots?.querySelector('dd'))).toBe('3/4');
    let copied = '';
    Object.defineProperty(navigator, 'clipboard', {
      configurable: true,
      value: { writeText: (t: string) => Promise.resolve(void (copied = t)) },
    });
    root.querySelector<HTMLButtonElement>('.head button.cmd')!.click();
    await vi.waitFor(() => expect(copied).toBe("python flow.py --units 'a b'"));
  });

  it('draws the pipeline graph in the timeline’s place, the switch above it, and the switch says which', async () => {
    const root = await overview({ journal: [row('a', true)] }, { chart: 'graph' });
    expect(root.querySelector('ca-waterfall')).toBeNull();
    expect(root.querySelector('.flow > cae-segmented + ca-pipeline-graph')).not.toBeNull();
    const nav = went(root);
    root.querySelector('cae-segmented')!.dispatchEvent(new CustomEvent('cae-change', { detail: { value: 'timeline' } }));
    expect(nav).toEqual([{ chart: 'timeline' }]);
  });

  it('makes the Outputs and Process tree headings the links to their tabs', async () => {
    const outputs = {
      contracts: [{ key: 'a', kind: 'k', unit: 'a', outputs: [{ path: 'out/a.json', status: 'valid' }] }],
      tally: { valid: 1, invalid: 0, refused: 0, pending: 0, failed: 0, running: 0 },
    } as unknown as RunState['outputs'];
    const root = await overview({ journal: [row('a', true)], outputs, procs: procs(1) }, { summary: { run: 'r', running: true } });
    const nav = went(root);
    root.querySelector<HTMLAnchorElement>('.figs dt a')!.click();
    root.querySelector<HTMLAnchorElement>('.parts h3 a.hl')!.click();
    expect(nav).toEqual([{ tab: 'outputs' }, { tab: 'procs' }]);
  });

  const panel = (name: string, scope?: 'run' | 'trends') => ({ name, title: name, description: '', icon: '', ...(scope ? { scope } : {}) });

  it('lists the run panels as custom views, never a trends panel, and none at all without a run panel', async () => {
    const both = await overview(
      { journal: [row('a', true)] },
      { info: { ...INFO, panels: [panel('cycle'), panel('quality', 'trends'), panel('cost', 'trends')] } },
    );
    expect([...both.querySelectorAll('.views .pcard b')].map((b) => b.textContent)).toEqual(['cycle']);
    document.body.replaceChildren();
    const trendsOnly = await overview({ journal: [row('a', true)] }, { info: { ...INFO, panels: [panel('quality', 'trends')] } });
    expect(trendsOnly.querySelector('.views')).toBeNull();
  });

  it('sums up a typed body by its title or first tile, an untyped one by its keys', async () => {
    const info = { ...INFO, panels: [panel('a'), panel('b'), panel('c'), panel('d')] };
    const root = await overview(
      {
        journal: [row('a', true)],
        panels: {
          a: { type: 'blocks', blocks: [{ type: 'tiles', tiles: [{ id: 'n', label: 'Topics', value: 12 }] }] },
          b: { type: 'table', title: 'Sources', columns: [], rows: [] },
          c: { type: 'columns', x: [], series: [] },
          d: { open: 1, closed: 2 },
        },
      },
      { info },
    );
    const peeks = [...root.querySelectorAll('.views .pcard')].map((c) => c.querySelector('.pc-peek')?.textContent ?? null);
    expect(peeks).toEqual(['Topics: 12', 'Sources', null, '2 keys: open, closed']);
  });
});
