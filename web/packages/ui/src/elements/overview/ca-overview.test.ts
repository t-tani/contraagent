// @vitest-environment happy-dom
// The overview's order: the run's state and its figures in one strip, an identity
// paused, the problems numbered as their rows in the timeline (the tasks that wait
// for an answer first), the first failure's case open, the tasks that recovered in
// one line; then the timeline, or the pipeline graph in its place.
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
/** Open the case of the first failure listed, as a click on its line does: every problem is a line until then. */
async function openCase(root: ShadowRoot): Promise<ShadowRoot> {
  const line = [...root.querySelectorAll('.prob:not(.ask)')][0]?.querySelector<HTMLButtonElement>('button.line');
  line?.click();
  await (root.host as HTMLElement & { updateComplete: Promise<unknown> }).updateComplete;
  return root;
}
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
    // How it ended, once and in the words the reader needs: no count, which the figures have.
    document.body.replaceChildren();
    const plan = { nodes: [{ key: 'a', kind: 'k', unit: 'a', state: 'failed', after: [] }], groups: [] } as unknown as RunState['plan'];
    const ended = await overview({ journal: [row('a', false)], plan, procs: { ...procs(0), alive: false } });
    const driver = ended.querySelector('.head ca-run-driver') as HTMLElement & { updateComplete: Promise<unknown> };
    await driver.updateComplete;
    expect(text(driver.shadowRoot!.querySelector('.drv-t'))).toBe('Tasks failed');
    // At most four figures, one number each: no count the problems or the timeline say again.
    expect([...root.querySelectorAll('.figs dt')].map(text)).toEqual(['Progress']);
    expect(text(root.querySelector('.figs .fig dd'))).toBe('1/2');
    expect(root.querySelector('.flow ca-waterfall')).not.toBeNull();
    expect(root.querySelector('ca-pipeline-graph')).toBeNull();
  });

  it('heads the page with one strip: the state with the command line to copy beside its time, then each figure its label over its value', async () => {
    const root = await overview({ journal: [row('a', false), row('b', true)], procs: { ...procs(0), alive: false } });
    const head = root.querySelector('.head')!;
    expect(head.classList.contains('hairline-grid')).toBe(true);
    expect([...head.children].map((c) => c.className)).toEqual(['st', 'figs']);
    expect(head.querySelector('.st ca-run-driver > button.cmd')).not.toBeNull();
    const fig = head.querySelector('.figs .fig')!;
    expect(text(fig.querySelector('dt'))).toBe('Progress');
    // The value in tabular digits; the bar a segment per status.
    expect(fig.querySelector('dd .val.num b')?.textContent).toBe('1');
    expect([...fig.querySelectorAll('.pbar i')].map((i) => i.getAttribute('data-tone'))).toEqual(['done', 'failed']);
  });

  it('puts a cost’s sessions with no cost and the run cost limit beside the cost, a line each', async () => {
    const plan = { nodes: [], groups: [], run_spend: { max_run_spend_usd: 5, spent_usd: 1.5 } } as unknown as RunState['plan'];
    const root = await overview({ journal: [row('a', true, { cost_usd: 1.5 }), row('b', true, { cost_unknown: 1 })], plan });
    const cost = [...root.querySelectorAll('.fig')].find((f) => text(f.querySelector('dt')) === 'Cost')!;
    expect(text(cost.querySelector('.val'))).toBe('$1.50');
    expect([...cost.querySelectorAll('.sub')].map(text)).toEqual(['1 not reported', '$1.50 of the $5.00 run cost limit']);
  });

  it('heads the problems with the tasks that wait for an answer, each with the question it waits on', async () => {
    const plan = {
      nodes: [
        { key: 'a', kind: 'k', unit: 'a', state: 'failed', after: [] },
        { key: 'q', kind: 'review', unit: 'cache', state: 'asked', after: [] },
      ],
      groups: [],
    } as unknown as RunState['plan'];
    const ask = (number: number, answer: unknown = null) => ({
      life: 0,
      number,
      after: 0,
      attempt: 0,
      session: 's',
      at: '',
      question: { tests: `t${number}` },
      answer,
    });
    const asks = { q: [ask(0, { value: {} }), ask(1)] } as unknown as RunState['asks'];
    const root = await overview({ journal: [row('a', false)], plan, asks });
    const probs = [...root.querySelectorAll('.prob')];
    expect(probs.map((p) => p.classList.contains('ask'))).toEqual([true, false]);
    const first = probs[0]!;
    expect(text(first.querySelector('.jstop'))).toBe('waiting for an answer');
    expect(first.querySelector('.jstop')?.getAttribute('data-tone')).toBe('attention');
    // The question it waits on: the latest with no answer, numbered from 1, its JSON whole in the tooltip.
    expect(text(first.querySelector('.q'))).toBe('Question #2 {"tests":"t1"}');
    expect(first.querySelector('.q')?.getAttribute('title')).toBe('{\n  "tests": "t1"\n}');
    // Its name leads to its questions; it has no case to open. A failure's case opens from its line.
    const sent: unknown[] = [];
    root.host.addEventListener('ca-open-task', (e) => sent.push((e as CustomEvent).detail));
    first.querySelector<HTMLAnchorElement>('a.nm')!.click();
    expect(sent).toEqual([{ key: 'q', view: 'life' }]);
    expect(first.querySelector('button.line')).toBeNull();
    expect(probs[1]!.querySelector('.case')).toBeNull();
    await openCase(root);
    expect(root.querySelectorAll('.prob')[1]!.querySelector('.case')?.getAttribute('data-tone')).toBe('failed');
  });

  it('says in one line under the head that an identity is paused, and leaves that rest out of the breakdowns', async () => {
    const until = new Date(Date.now() + 3600e3).toISOString();
    const plan = {
      nodes: [],
      groups: [],
      rests: [
        { credential: 'personal', window: 'five_hour', pct: 93, cap: 90, until, since: '2026-10-14T00:00:00Z' },
        { credential: 'work', window: 'five_hour', pct: 95, cap: 90, since: '2026-10-14T00:00:00Z', ended: '2026-10-14T00:10:00Z' },
      ],
    } as unknown as RunState['plan'];
    const root = await overview({ journal: [row('a', true)], plan });
    const lines = [...root.querySelectorAll('.rest')];
    expect(lines).toHaveLength(1);
    expect([...lines[0]!.querySelectorAll('.f')].map(text).slice(0, 3)).toEqual([
      'Identity personal paused',
      '5-hour usage 93%',
      'limit 90%',
    ]);
    expect(lines[0]!.previousElementSibling?.classList.contains('head')).toBe(true);
    expect(root.querySelector('ca-quota')!.rests.map((r) => r.credential)).toEqual(['work']);
  });

  it('passes the task open beside it to the timeline', async () => {
    const root = await overview({ journal: [row('a', true)] }, { taskKey: 'a' });
    expect(root.querySelector('ca-waterfall')!.taskKey).toBe('a');
  });

  it('numbers the problems as the timeline numbers their rows, each a line that opens its case', async () => {
    const root = await overview({ journal: [row('a', false), row('b', false, { reason: 'second' })] });
    expect([...root.querySelectorAll('.prob button.line')].map((l) => l.getAttribute('aria-expanded'))).toEqual(['false', 'false']);
    expect(root.querySelector('.case')).toBeNull();
    await openCase(root);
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

  it('on a phone, shows the first failure as its line, cause and place, its case opened by the line', async () => {
    const root = await overview({
      journal: [row('a', false, { executor: 'python', raised: { type: 'ValueError', message: 'boom', file: 'x/tasks.py', line: 7 } })],
    });
    const el = root.host as HTMLElement & { updateComplete: Promise<unknown> };
    (el as unknown as { narrow: boolean }).narrow = true;
    await el.updateComplete;
    const line = root.querySelector<HTMLButtonElement>('.prob button.line')!;
    expect(line.getAttribute('aria-expanded')).toBe('false');
    expect(root.querySelector('.case')).toBeNull();
    // The cause and the place in one line, no links beside it: they are in the case.
    expect(text(line.querySelector('.why'))).toBe('boom tasks.py:7');
    expect(root.querySelector('.pl .go')).toBeNull();
    line.click();
    await el.updateComplete;
    expect(root.querySelector('.case .cause')?.textContent).toBe('boom');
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
    const root = await openCase(await overview({ journal: [row('a', false)], plan, outputs }));
    // Its cause once, then what it did beyond itself in one line: the flow call it stopped first.
    expect(text(root.querySelector('.case .cause'))).toBe('boom');
    expect([...root.querySelectorAll('.case .eff')].map(text)).toEqual(['This failure stopped review_loop at flow.py:42']);
    // With no flow call stopped, the later tasks it kept from starting; its file not written goes without saying.
    document.body.replaceChildren();
    const later = await openCase(await overview({ journal: [row('a', false)], plan: { ...plan, flow_calls: [] }, outputs }));
    expect([...later.querySelectorAll('.case .eff')].map(text)).toEqual(['1 later task not started later · c']);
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
    const raised = { type: 'ValueError', message: 'x', file: 'tasks.py', line: 13 };
    const py = await openCase(await overview({ journal: [row('py', false, { executor: 'python', raised })] }, { client }));
    await vi.waitFor(() => expect(py.querySelector('.case cae-code')).not.toBeNull());
    const code = py.querySelector('.case cae-code') as HTMLElement & { code: string; start: number; highlight: number[] };
    expect([code.code, code.start]).toEqual(['def k():\n    raise ValueError("x")', 12]);
    // The line it raised on is marked, and the problem's line names it as the place.
    await vi.waitFor(() => expect(code.highlight).toEqual([13]));
    expect(text(py.querySelector('.pl .at'))).toBe('tasks.py:13');
    document.body.replaceChildren();
    // A line of another file, or one outside the source shown, is not marked.
    const elsewhere = await openCase(
      await overview({ journal: [row('py', false, { executor: 'python', raised: { ...raised, file: 'helpers.py' } })] }, { client }),
    );
    await vi.waitFor(() => expect(elsewhere.querySelector('.case cae-code')).not.toBeNull());
    expect((elsewhere.querySelector('.case cae-code') as HTMLElement & { highlight: number[] }).highlight).toEqual([]);
    document.body.replaceChildren();
    const agent = await openCase(await overview({ journal: [row('ag', false)] }, { client }));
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

  it('folds the tasks that recovered into one quiet line that opens to them, and lists no problem for them', async () => {
    const root = await overview({ journal: [row('a', false), { ...row('a', true), attempt: 1 }] });
    expect(root.querySelector('.prob')).toBeNull();
    const line = root.querySelector<HTMLButtonElement>('.probs .rec button.line')!;
    expect(text(line)).toBe('›✓ 1 task done after a retry, a correction or a model switch');
    expect(line.getAttribute('aria-expanded')).toBe('false');
    line.click();
    await (root.host as HTMLElement & { updateComplete: Promise<unknown> }).updateComplete;
    expect([...root.querySelectorAll('.rec li')].map(text)).toEqual(['k · a Failed 1 → done']);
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

  it('keeps the breakdowns closed under one heading, the Process tree heading a link to its tab', async () => {
    const root = await overview({ journal: [row('a', true)], procs: procs(1) }, { summary: { run: 'r', running: true } });
    const details = root.querySelector<HTMLDetailsElement>('details.parts-d')!;
    expect(details.open).toBe(false);
    expect(text(details.querySelector('summary'))).toBe('Breakdowns');
    const nav = went(root);
    root.querySelector<HTMLAnchorElement>('.parts h3 a.hl')!.click();
    expect(nav).toEqual([{ tab: 'procs' }]);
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
