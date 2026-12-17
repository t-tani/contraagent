// @vitest-environment happy-dom
// One task's detail: fetched for the task shown, then its header and the pane
// of the view chosen.
import type { ContractSpec, EmittedLife, JournalRow, MonitorClient, Plan, TaskAsk, TaskDetail, TaskNotice } from '@contraagent/api';
import { describe, expect, it, vi } from 'vitest';
import { emptyDetail } from '../../controllers/task-detail.js';
import { localTime } from '../../words/format.js';
import './ca-task-view.js';
import type { CaTaskView } from './ca-task-view.js';

const row = (key: string, extra: Partial<JournalRow> = {}): JournalRow => ({
  ts: '2026-10-11T00:00:01',
  key,
  kind: key.split('-')[0]!,
  unit: key.split('-')[1] ?? '',
  stop: 'completed',
  ok: true,
  wall_s: 1.5,
  ...extra,
});
const spec = (path: string, extra: Partial<ContractSpec> = {}): ContractSpec =>
  ({
    path,
    schema_name: 'Review',
    schema_ref: '',
    fields: [],
    required: true,
    fresh: true,
    status: 'valid',
    file: { exists: true, content: { ok: true }, size: 10, mtime: null, truncated: false },
    ...extra,
  }) as unknown as ContractSpec;

/** review · a: failed once, then done; reads one file and writes one. */
const review: TaskDetail = {
  ...emptyDetail('review-a'),
  rows: [row('review-a', { stop: 'error', ok: false, attempt: 0, reason: 'tool crashed' }), row('review-a', { attempt: 1 })],
  io: {
    params: { depth: 2 },
    inputs: [spec('/r/in/a.md', { schema_name: 'text' })],
    outputs: [spec('/r/out/review/a.json')],
    executor: 'agent',
    upstream: [],
    downstream: [{ key: 'write-a', kind: 'write', unit: 'a', executor: 'agent' }],
  } as unknown as TaskDetail['io'],
};
const python: TaskDetail = {
  ...emptyDetail('python:score-a'),
  rows: [row('python:score-a', { kind: 'score', unit: 'a', executor: 'python' })],
  io: { ...emptyDetail('x').io, executor: 'python' },
};

/**
 * A client whose `task` answers from `details` on a later task, or once the key's
 * promise in `held` settles; the keys asked for, and the keys answered, in order.
 */
function fakeClient(details: Record<string, TaskDetail>, held: Record<string, Promise<void>> = {}) {
  const asked: string[] = [];
  const answered: string[] = [];
  const client = {
    baseUrl: '',
    task: async (_run: string, key: string) => {
      asked.push(key);
      const d = details[key];
      await (held[key] ?? new Promise((done) => setTimeout(done, 0)));
      answered.push(key);
      if (!d) throw new Error('404');
      return d;
    },
  } as unknown as MonitorClient;
  return { client, asked, answered };
}

const text = (e: Element | null | undefined) => (e?.textContent ?? '').replace(/\s+/g, ' ').trim();

/** A task view, its detail shown (no longer "Loading…"). */
async function view(props: Partial<CaTaskView>): Promise<CaTaskView> {
  const el = document.createElement('ca-task-view');
  Object.assign(el, { run: 'r', ...props });
  document.body.append(el);
  await el.updateComplete;
  await vi.waitFor(() => expect(text(el.shadowRoot!.querySelector('.taskmeta'))).not.toMatch(/Loading…/));
  await el.updateComplete;
  return el;
}

const root = (el: CaTaskView) => el.shadowRoot!;

describe('ca-task-view', () => {
  it('shows the names the task claims as its locks', async () => {
    const node = {
      key: 'review-a',
      kind: 'review',
      unit: 'a',
      claims: ['topic:a', 'topic:b'],
      after: [],
      executor: 'agent',
      flow: [],
      created_from: [],
      flow_call: '0',
      ts: '',
      state: 'done',
      group: 0,
      row: 0,
    };
    const plan = { nodes: [node], groups: [] } as unknown as Plan;
    const { client } = fakeClient({ 'review-a': review });
    const el = await view({ client, taskKey: 'review-a', plan });
    const metas = [...root(el).querySelectorAll('.taskmeta .meta')];
    const locks = metas.find((m) => text(m).startsWith('Locks'));
    expect(text(locks)).toBe('Locks topic:atopic:b');
    expect([...locks!.children].map(text)).toEqual(['topic:a', 'topic:b']);
    expect(locks!.getAttribute('title')).toBe('Names this task holds while it runs (claims)');
    el.remove();
  });

  it('shows its input files, the lineage of its earlier and later tasks, where its failure stopped a flow call, and a divergence', async () => {
    const sha = 'ab'.repeat(32);
    const count: TaskDetail = {
      ...emptyDetail('count-a'),
      rows: [
        row('count-a', { attempt: 0, fingerprint_parts: { definition: 'd1', params: 'p1' } }),
        row('count-a', {
          ts: '2026-10-11T00:00:09',
          attempt: 0,
          ok: false,
          stop: 'error',
          reason: 'boom',
          fingerprint_parts: { definition: 'd1', params: 'p2' },
          rerun: 'divergence: the flow gave it other params; changed: its params',
        }),
      ],
      io: {
        ...emptyDetail('count-a').io,
        input_files: [
          { param: 'note', root: 'out', path: 'write/a.md', sha256: sha, writer: 'write-a', check: 'passed', reason: '' },
          {
            param: 'spec',
            path: 'in/spec.md',
            sha256: sha,
            writer: null,
            check: 'refused',
            reason: 'input file in/spec.md changed after the task call',
          },
          { param: 'data', root: 'data', path: '2026/x.csv', sha256: sha, writer: null, check: 'passed', reason: '' },
        ],
        upstream: [
          { key: 'write-a', kind: 'write', unit: 'a', executor: 'agent', outputs: [], lineage: ['given_from'] },
          { key: 'index-a', kind: 'index', unit: 'a', executor: 'agent', outputs: [], lineage: ['after'] },
          { key: 'plan-a', kind: 'plan', unit: 'a', executor: 'agent', outputs: [], lineage: ['created_from'] },
        ],
        downstream: [
          { key: 'report', kind: 'report', unit: '', executor: 'python', lineage: ['given_from', 'created_from'] },
          { key: 'publish', kind: 'publish', unit: '', executor: 'agent', lineage: ['after'] },
        ],
      },
    };
    const plan = {
      nodes: [],
      groups: [],
      flow_calls: [
        {
          id: '0.1',
          parent: '0',
          function: 'flows.review_loop',
          flow: [],
          state: 'raised',
          error: 'TaskFailed: count-a',
          raised_at: { function: 'flows.review_loop', file: 'flows.py', line: 42, loops: [] },
          raised_by: 'count-a',
          unawaited: [],
        },
      ],
    } as unknown as Plan;
    const { client } = fakeClient({ 'count-a': count });
    const el = await view({ client, taskKey: 'count-a', plan });
    const meta = text(root(el).querySelector('.taskmeta'));
    expect(text(root(el).querySelector('.taskmeta .stopped'))).toBe('This failure stopped review_loop at flows.py:42');
    expect(text(root(el).querySelector('.taskmeta .rerun'))).toBe('Ran again after a resume | divergence | Changed: params divergence');
    expect(meta).toContain('divergence');

    el.view = 'input';
    await el.updateComplete;
    const files = [...root(el).querySelectorAll('.pane .infile')].map(text);
    expect(files).toEqual([
      'same content at the startout/write/a.md Param note | sha256 abababababab | Output of write · a',
      'changed before the startin/spec.md Param spec | sha256 abababababab input file in/spec.md changed after the task call',
      'same content at the startdata: 2026/x.csv Param data | sha256 abababababab',
    ]);
    const tips = [...root(el).querySelectorAll('.pane .infile .ct-path')].map((t) => t.getAttribute('title'));
    expect(tips[2]).toBe('2026/x.csv in the input root data');
    const tags = [...root(el).querySelectorAll('.pane .upstream .lineage')].map((t) => [text(t), t.getAttribute('data-lineage')]);
    expect(tags).toEqual([
      ['given output', 'given_from'],
      ['runs after', 'after'],
      ['created after result', 'created_from'],
    ]);

    el.view = 'output';
    await el.updateComplete;
    expect([...root(el).querySelectorAll('.pane .down')].map(text)).toEqual(['given outputreport', 'runs afterpublish']);
    el.remove();
  });

  it('loads the task and shows its header: name, verdict, a chip per attempt', async () => {
    const { client, asked } = fakeClient({ 'review-a': review });
    const el = await view({ client, taskKey: 'review-a' });
    expect(asked).toEqual(['review-a']);
    expect(text(root(el).querySelector('.tm-name'))).toBe('review · a');
    // The state on the facts line, the cause on a line of its own.
    expect(text(root(el).querySelector('.tm-state'))).toBe('Done on attempt 2');
    expect(text(root(el).querySelector('.verdict'))).toBe('First failure: tool crashed');
    expect([...root(el).querySelectorAll('.runchip')].map((c) => c.className.replace(/\s+/g, ' ').trim())).toEqual([
      'runchip bad',
      'runchip ok',
    ]);
    el.remove();
  });

  it('says a task cancelled after a failed attempt is cancelled, not done', async () => {
    const cancelled: TaskDetail = {
      ...emptyDetail('fix-a'),
      rows: [row('fix-a', { stop: 'error', ok: false, reason: 'tool crashed' }), row('fix-a', { stop: 'cancelled', ok: false })],
    };
    const { client } = fakeClient({ 'fix-a': cancelled });
    const el = await view({ client, taskKey: 'fix-a' });
    expect(text(root(el).querySelector('.tm-state'))).toBe('Cancelled');
    el.remove();
  });

  it("says an agent task's partial result in the words of the stop its launch ended on", async () => {
    const stopped: TaskDetail = {
      ...emptyDetail('scan-a'),
      rows: [row('scan-a', { stop: 'partial', ok: true, reason: 'timeout' })],
      io: {
        ...review.io,
        outputs: [
          spec('/r/out/scan/a.jsonl', {
            format: 'jsonl',
            schema_name: 'Rows[Finding]',
            fields: [{ name: 'line', type: 'integer', required: true }],
            file: { exists: true, content: [{ line: 1 }, { line: 2 }], size: 24, truncated: false },
          }),
        ],
      },
    };
    const { client } = fakeClient({ 'scan-a': stopped });
    const el = await view({ client, taskKey: 'scan-a' });
    expect(text(root(el).querySelector('.tm-state'))).toBe('Partly done');
    expect(text(root(el).querySelector('.verdict'))).toBe('timed out');
    el.view = 'output';
    await vi.waitFor(() => expect(text(root(el).querySelector('.pane'))).toContain('JSON Lines, one object of schema Finding per line'));
    const pane = text(root(el).querySelector('.pane'));
    expect(pane).toContain('2 rows');
    el.remove();
  });

  it("lists the files each attempt changed, and a failed attempt's removed ones", async () => {
    const changed: TaskDetail = {
      ...emptyDetail('write-a'),
      rows: [
        row('write-a', {
          stop: 'timeout',
          ok: false,
          attempt: 0,
          changes: { created: ['t/a/x.md'], modified: [], deleted: [], removed: ['t/a/x.md'] },
        }),
        row('write-a', { attempt: 1, changes: { created: ['t/a/y.md'], modified: ['t/a/old.md'], deleted: ['t/a/gone.md'], removed: [] } }),
      ],
    };
    const { client } = fakeClient({ 'write-a': changed });
    const el = await view({ client, taskKey: 'write-a' });
    const fold = [...root(el).querySelectorAll('details.io-fold')].find((d) => text(d.querySelector('summary')) === '4 changed files');
    expect(fold).toBeDefined();
    expect(fold!.querySelector('summary')!.getAttribute('title')).toBe(
      "Files under the task's declared patterns that its attempts created, modified or deleted (changes)",
    );
    expect([...fold!.querySelectorAll('li')].map(text)).toEqual([
      'Attempt 1 | t/a/x.md | created, removed after the failed attempt',
      'Attempt 2 | t/a/y.md | created',
      'Attempt 2 | t/a/old.md | modified',
      'Attempt 2 | t/a/gone.md | deleted',
    ]);
    el.remove();
  });

  it("names a failed attempt's files that its kind kept", async () => {
    const kept: TaskDetail = {
      ...emptyDetail('write-a'),
      rows: [
        row('write-a', {
          stop: 'timeout',
          ok: false,
          attempt: 0,
          changes: { created: ['t/a/x.md'], modified: [], deleted: [], removed: [], kept: ['t/a/x.md'] },
        }),
      ],
    };
    const { client } = fakeClient({ 'write-a': kept });
    const el = await view({ client, taskKey: 'write-a' });
    const fold = [...root(el).querySelectorAll('details.io-fold')].find((d) => text(d.querySelector('summary')) === '1 changed file');
    expect([...fold!.querySelectorAll('li')].map(text)).toEqual(['t/a/x.md | created, kept after the failed attempt']);
    el.remove();
  });

  it('marks an attempt with its safety stops, still done, and lists each with its known facts', async () => {
    const stopped: TaskDetail = {
      ...emptyDetail('review-a'),
      rows: [
        row('review-a', { stop: 'error', ok: false, attempt: 0, safety_stops: [{ part: 'response', model: 'opus' }] }),
        row('review-a', {
          attempt: 1,
          safety_stops: [{ part: 'tool', model: 'haiku', category: 'cyber', tool: 'WebFetch' }, { part: 'unread' }],
        }),
      ],
    };
    const { client } = fakeClient({ 'review-a': stopped });
    const el = await view({ client, taskKey: 'review-a' });
    const chips = [...root(el).querySelectorAll('.runchip')];
    // Its facts apart by space, each a part of its own: no separators.
    expect([...chips[1]!.querySelectorAll('.rc-f')].map(text)).toEqual(['Attempt 2', 'done', '1.5s', '2 safety stops']);
    expect(chips[1]!.className).toContain('ok');
    const fold = [...root(el).querySelectorAll('details.io-fold')].find((d) => text(d.querySelector('summary')) === '3 safety stops');
    expect(fold!.querySelector('summary')!.getAttribute('title')).toBe(
      'A safety classifier stopped part of the agent session, and the session went on (safety_stops)',
    );
    expect([...fold!.querySelectorAll('li')].map(text)).toEqual([
      'Attempt 1 | model response | opus',
      'Attempt 2 | tool request | haiku | cyber | WebFetch',
      'Attempt 2 | unrecognized',
    ]);
    el.remove();
  });

  it("shows the pipeline's own columns: the latest attempt's, and each attempt's in its chip", async () => {
    const custom: TaskDetail = {
      ...emptyDetail('write-a'),
      rows: [row('write-a', { stop: 'timeout', ok: false, attempt: 0 }), row('write-a', { attempt: 1, effect: 'new', counts: { a: 1 } })],
      row_extras: ['effect', 'counts'],
    };
    const { client } = fakeClient({ 'write-a': custom });
    const el = await view({ client, taskKey: 'write-a' });
    const chips = [...root(el).querySelectorAll('.runchip')];
    expect(chips[1]!.getAttribute('title')).toContain('effect: new\ncounts: {"a":1}');
    expect(chips[0]!.getAttribute('title')).not.toContain('effect');
    expect(text(root(el).querySelector('.taskmeta'))).toContain('effect');
    expect(text(root(el).querySelector('.taskmeta'))).toContain('{"a":1}');
    expect([...root(el).querySelectorAll('details.io-fold summary')].map(text)).not.toContain('row_extras');
    el.remove();
  });

  it('writes flat rate for the cost of sessions on a subscription: the task, each attempt and each hop, the source in the tooltip', async () => {
    const flat = {
      model: 'opus',
      credential: 'plan',
      cost_usd: 0,
      billing: 'flat-rate',
      billing_from: 'declared',
      stop: 'completed',
    } as const;
    const metered = {
      model: 'gpt',
      credential: 'key',
      cost_usd: 0.5,
      billing: 'metered',
      billing_from: 'agent',
      stop: 'completed',
    } as const;
    const billed: TaskDetail = {
      ...emptyDetail('write-a'),
      rows: [
        row('write-a', { stop: 'timeout', ok: false, attempt: 0, cost_usd: 0, list_price_usd: 0.8, hops: [{ ...flat, stop: 'timeout' }] }),
        row('write-a', { attempt: 1, cost_usd: 0.5, hops: [{ ...flat, stop: 'rate_limited' }, metered] }),
      ],
    };
    const { client } = fakeClient({ 'write-a': billed });
    const el = await view({ client, taskKey: 'write-a', view: 'output' });
    const fromConfig = 'Flat rate: a subscription, charged no money for each call, as declared in the config';
    const chips = [...root(el).querySelectorAll('.runchip')];
    expect(text(chips[0])).toContain('flat rate');
    expect(chips[0]!.getAttribute('title')).toContain(fromConfig);
    expect(text(chips[1])).toContain('$0.500');
    // The task's cost holds a metered session: a cost, not flat rate.
    expect(text(root(el).querySelector('.taskmeta'))).toContain('$0.500');
    const cells = [...root(el).querySelectorAll('.pane tr')].map((tr) => [...tr.querySelectorAll('td')].map(text)).filter((r) => r.length);
    const costs = cells.map((r) => r.find((v) => v === 'flat rate' || v.startsWith('$')));
    // Attempt 1 (one hop, its own row only), attempt 2, then its two hops.
    expect(costs).toEqual(['flat rate', '$0.500', 'flat rate', '$0.500']);
    const flatCell = [...root(el).querySelectorAll('.pane td')].find((td) => text(td) === 'flat rate')!;
    expect(flatCell.getAttribute('title')).toBe(fromConfig);
    el.remove();
  });

  it('switches its pane with the view: transcript, input, output, definition', async () => {
    const { client } = fakeClient({ 'review-a': review });
    const el = await view({ client, taskKey: 'review-a' });
    // The label, then the count badge.
    const tabs = () => [...root(el).querySelectorAll('.tview')].map((t) => [text(t), t.getAttribute('aria-selected')]);
    expect(tabs()).toEqual([
      ['Transcript', 'true'],
      ['Input2', 'false'],
      ['Output1', 'false'],
      ['Definition', 'false'],
    ]);
    // No stream: the reason there is no transcript, in place of it.
    expect([...root(el).querySelectorAll('.notrans > *')].map(text)).toEqual(['No transcript', 'not saved (keep_transcripts = false)']);
    expect(root(el).querySelector('.pane')).toBeNull();

    el.view = 'input';
    await el.updateComplete;
    const headings = () => [...root(el).querySelectorAll('.pane h4.sect-h')].map(text);
    expect(headings()).toEqual(['Parameters', 'Input files', 'Checked files it reads', 'Earlier tasks', 'Prompt']);
    expect(root(el).querySelectorAll('.pane .io-card')).toHaveLength(1);

    el.view = 'output';
    await el.updateComplete;
    // The tab names the files and the header the attempts: no heading says them again.
    expect(headings()).toEqual(['Later tasks']);
    expect(text(root(el).querySelector('.pane .down'))).toBe('write · a');

    el.view = 'definition';
    await el.updateComplete;
    expect(root(el).querySelector('.pane ca-definition')).not.toBeNull();
    el.remove();
  });

  it('sends ca-navigate for a view tab and ca-open-task for a later task', async () => {
    const { client } = fakeClient({ 'review-a': review });
    const el = await view({ client, taskKey: 'review-a', view: 'output' });
    const sent: [string, unknown][] = [];
    for (const name of ['ca-navigate', 'ca-open-task']) el.addEventListener(name, (e) => sent.push([name, (e as CustomEvent).detail]));
    root(el).querySelectorAll<HTMLButtonElement>('.tview')[1]!.click();
    root(el).querySelector<HTMLButtonElement>('.down .taskchip')!.click();
    expect(sent).toEqual([
      ['ca-navigate', { view: 'input' }],
      ['ca-open-task', { key: 'write-a' }],
    ]);
    el.remove();
  });

  it('opens a Python task on its output, with no transcript tab', async () => {
    const { client } = fakeClient({ 'python:score-a': python });
    const el = await view({ client, taskKey: 'python:score-a' });
    expect([...root(el).querySelectorAll('.tview')].map(text)).toEqual(['Input', 'Output', 'Definition']);
    expect(root(el).querySelector('.tview.sel')?.textContent?.trim()).toBe('Output');
    expect(text(root(el).querySelector('.tm-name'))).toBe('score · a');
    el.remove();
  });

  it('shows only the task asked for last, and an empty detail when the request fails', async () => {
    // review · a is still being fetched when python:score-a is asked for; it answers last.
    let answerReview!: () => void;
    const reviewHeld = new Promise<void>((done) => (answerReview = done));
    const { client, asked, answered } = fakeClient({ 'review-a': review, 'python:score-a': python }, { 'review-a': reviewHeld });
    const el = document.createElement('ca-task-view');
    Object.assign(el, { run: 'r', client, taskKey: 'review-a' });
    document.body.append(el);
    await el.updateComplete;
    el.taskKey = 'python:score-a';
    await el.updateComplete;
    await vi.waitFor(() => expect(answered).toEqual(['python:score-a']));
    answerReview();
    await vi.waitFor(() => expect(answered).toEqual(['python:score-a', 'review-a']));
    await el.updateComplete;
    expect(asked).toEqual(['review-a', 'python:score-a']);
    expect(text(root(el).querySelector('.tm-name'))).toBe('score · a');

    el.taskKey = 'gone-x';
    await el.updateComplete;
    expect(text(root(el).querySelector('.taskmeta'))).toBe('gone-x Loading…');
    await vi.waitFor(() => expect(text(root(el).querySelector('.tm-name'))).toBe('gone-x'));
    expect(text(root(el).querySelector('.tm-static'))).toBe('Waiting');
    el.remove();
  });

  /** A life of emitted rows, one per `ids`, emitted by `attempts[i]` (0 by default). */
  const life = (n: number, ids: string[], ended: boolean, attempts: number[] = []): EmittedLife => ({
    life: n,
    rows: ids.map((id, seq) => ({
      seq,
      attempt: attempts[seq] ?? 0,
      session: '0.a',
      at: '2026-10-11T00:00:0' + seq,
      row: { id, where: `a.py:${seq}` },
    })),
    ended,
    count: ended ? ids.length : null,
  });

  it('shows the rows it emitted on a view of their own, the newest first, a column per field, with those the run feed brings', async () => {
    const survey: TaskDetail = { ...review, key: 'survey-a', emitted: [life(0, ['f1', 'f2'], false)] };
    const { client } = fakeClient({ 'survey-a': survey });
    const el = await view({ client, taskKey: 'survey-a', view: 'emitted' });
    expect([...root(el).querySelectorAll('.tview')].map(text)).toEqual(['Transcript', 'Emitted rows2', 'Input2', 'Output1', 'Definition']);
    const cells = () => [...root(el).querySelectorAll('.erows tbody tr')].map((tr) => [...tr.querySelectorAll('td')].slice(0, 3).map(text));
    expect([...root(el).querySelectorAll('.erows th')].map(text)).toEqual(['#Number', 'id', 'where', 'Emitted at']);
    expect(cells()).toEqual([
      ['2', 'f2', 'a.py:1'],
      ['1', 'f1', 'a.py:0'],
    ]);
    // The time's tooltip: its date, and the session that emitted the row.
    expect(root(el).querySelector('.erows td.at')?.getAttribute('title')).toMatch(/ \| 0\.a$/);
    // A row the feed brings is added once; one the detail holds already is not added again.
    el.emitted = { 'survey-a': [life(0, ['f1', 'f2', 'f3'], false)] };
    await el.updateComplete;
    expect(cells().map((c) => c[1])).toEqual(['f3', 'f2', 'f1']);
    expect(text(root(el).querySelector('.tview.sel'))).toBe('Emitted rows3');
    // The run ended while the task ran: its life has no end, said above its newest row, with no heading for a single life.
    expect(text(root(el).querySelector('.emitted .life'))).toBe('The run stopped before this task ended');
    expect(root(el).querySelector('.emitted h4')).toBeNull();
    expect(root(el).querySelector('.emitted .life + .erows')).not.toBeNull();
    el.remove();
  });

  it('heads each life of rows when the task ran in more than one start of the run, the latest first, with the attempts named', async () => {
    const survey: TaskDetail = { ...review, key: 'survey-a', emitted: [life(0, ['f1'], false), life(1, ['f1', 'f2'], true, [0, 1])] };
    const { client } = fakeClient({ 'survey-a': survey });
    const el = await view({ client, taskKey: 'survey-a', view: 'emitted' });
    // The newest row's number is how many a life holds: no count beside its heading.
    expect([...root(el).querySelectorAll('.emitted .life')].map(text)).toEqual([
      'Resumed run',
      'First runThe run stopped before this task ended',
    ]);
    const [latest] = root(el).querySelectorAll('.erows');
    expect([...latest!.querySelectorAll('th')].map(text)).toEqual(['#Number', 'id', 'where', 'Attempt', 'Emitted at']);
    expect([...latest!.querySelectorAll('tbody td.n')].map(text)).toEqual(['2', '2', '1', '1']);
    el.remove();
  });

  it('marks the rows a resumed run carried, with the time and the session of the row a session emitted', async () => {
    const resumed = life(1, ['f1', 'f2'], true, [0, 1]);
    resumed.rows[0] = { ...resumed.rows[0]!, at: '2026-10-12T00:00:00', session: '1.b', carried_from: 0 };
    const survey: TaskDetail = { ...review, key: 'survey-a', emitted: [life(0, ['f1'], false), resumed] };
    const { client } = fakeClient({ 'survey-a': survey });
    const el = await view({ client, taskKey: 'survey-a', view: 'emitted' });
    const [latest] = root(el).querySelectorAll('.erows');
    const times = [...latest!.querySelectorAll('tbody td.at')];
    expect(times.map((td) => td.querySelector('.carried') !== null)).toEqual([false, true]);
    expect(text(times[1]!.querySelector('.carried'))).toBe('carried');
    expect(times[1]!.querySelector('.carried')?.getAttribute('title')).toBe('Emitted in First run (carried_from)');
    // Its time and session are those of the row of the first run.
    expect(times[1]!.getAttribute('title')).toMatch(/ \| 0\.a$/);
    expect(times[0]!.querySelector('.carried')).toBeNull();
    el.remove();
  });

  it('has no view of rows for a task that emits none, and opens on its transcript when asked for one', async () => {
    const { client } = fakeClient({ 'review-a': review });
    const el = await view({ client, taskKey: 'review-a', view: 'emitted' });
    expect([...root(el).querySelectorAll('.tview')].map(text)).not.toContain('Emitted rows');
    expect(text(root(el).querySelector('.tview.sel'))).toBe('Transcript');
    expect(root(el).querySelector('.notices')).toBeNull();
    el.remove();
  });

  it('shows the notices sent to it as a timeline: who sent each and when, and where it was handed or why it was not sent', async () => {
    const notice = (n: Partial<TaskNotice>): TaskNotice => ({ number: 0, text: '', sender: 'person', life: 0, at: '', handed: [], ...n });
    const handed = (point: string, session: string) => ({ session, point, at: '2026-10-11T00:00:05' });
    const clock = (at: string) => localTime(at);
    const notices = [
      notice({ text: 'Look at the tests too.', at: '2026-10-11T00:00:01', handed: [handed('turn', '0.a'), handed('start', '1.b')] }),
      notice({ number: null, text: 'f2 is no', sender: 'flow', refused: 'long', length: 40 }),
      notice({ number: 1, text: 'Stop after f3.', sender: 'flow' }),
    ];
    const { client } = fakeClient({ 'review-a': { ...review, notices } });
    const el = await view({ client, taskKey: 'review-a' });
    const items = [...root(el).querySelectorAll('.notices .nt')];
    expect(text(root(el).querySelector('.notices .nh'))).toBe('3 notices');
    expect(items.map((li) => li.getAttribute('data-state'))).toEqual(['handed', 'refused', 'waiting']);
    expect(items.map((li) => text(li.querySelector('.ntext')))).toEqual(['Look at the tests too.', 'f2 is no…', 'Stop after f3.']);
    // Two lines a notice: its text and when, then who sent it and the first session it was handed to (+1 for each other),
    // each handing in the tooltip: when, where, which session.
    expect(items.map((li) => text(li.querySelector('.nout')))).toEqual([
      '✓ handed after tool calls +1',
      '✕ not sent | length limit | 40 characters',
      '◌ not handed',
    ]);
    expect(items[0]!.querySelector('.nout')?.getAttribute('title')?.split('\n')).toHaveLength(2);
    expect(items[0]!.querySelector('.nout')?.getAttribute('title')).toContain('1.b');
    // Who sent it, never "sent" for one that was not.
    expect(items.map((li) => text(li.querySelector('.nfrom')))).toEqual(['From a person', 'From flow code', 'From flow code']);
    expect(text(items[0]!.querySelector('.nat'))).toBe(clock(notices[0]!.at));
    expect(text(items[0]!.querySelector('.nl'))).toBe('From a person | ✓ handed after tool calls +1');
    // The run feed's notices replace the detail's: the notice was handed since.
    el.notices = { 'review-a': [notices[0]!, notices[1]!, { ...notices[2]!, handed: [handed('final', '1.b')] }] };
    await el.updateComplete;
    expect(text(root(el).querySelectorAll('.notices .nout')[2])).toBe('✓ handed as the agent was about to stop');
    el.remove();
  });

  it('shows the id flow code gave a notice, and what became of it as flow code reads it, while the run goes on', async () => {
    const notice = (n: Partial<TaskNotice>): TaskNotice => ({ number: 0, text: '', sender: 'flow', life: 0, at: '', handed: [], ...n });
    const notices = [
      notice({ text: 'Look at f1.', id: 'f1-hint', outcome: 'untaken' }),
      notice({ number: null, text: 'Look at f2.', id: 'f1-hint', refused: 'reused', outcome: 'reused' }),
      notice({ number: 1, text: 'Stop after f3.', outcome: null }),
      notice({ number: 2, text: 'Look at the tests too.', sender: 'person' }),
    ];
    const plan = { nodes: [{ key: 'review-a', kind: 'review', unit: 'a', after: [], state: 'running' }], groups: [] } as unknown as Plan;
    const { client } = fakeClient({ 'review-a': { ...review, rows: [], notices } });
    const el = await view({ client, taskKey: 'review-a', plan, live: true });
    const items = [...root(el).querySelectorAll('.notices .nt')];
    expect(items.map((li) => li.getAttribute('data-state'))).toEqual(['waiting', 'refused', 'waiting', 'waiting']);
    // A decided outcome holds while the task goes on: its life ended before a session took it. An id flow code reused
    // with another text is its own refusal, never a length limit.
    expect(items.map((li) => text(li.querySelector('.nl')))).toEqual([
      'From flow code | id f1-hint | ◌ not handed',
      'From flow code | id f1-hint | ✕ not sent | id reused',
      'From flow code | ◌ not handed yet',
      'From a person | ◌ not handed yet',
    ]);
    expect(items[1]!.querySelector('.nid')?.getAttribute('title')).toBe('Pending.notify(id=)');
    expect(items[2]!.querySelector('.nid')).toBeNull();
    el.remove();
  });

  it('shows the questions it asked on a view of their own, the newest first, each with its answer and when a session was handed it', async () => {
    const at = (s: number) => `2026-10-11T00:00:0${s}`;
    const ask = (number: number, answer: TaskAsk['answer']): TaskAsk => ({
      life: 0,
      number,
      attempt: 0,
      session: '0.a',
      at: at(number),
      question: { tests: `t${number}` },
      answer,
    });
    const handed = (session: string, s: number) => ({ session, at: at(s) });
    const asks = [
      ask(0, { number: 0, value: { passed: true }, at: at(1), handed: [handed('0.a', 2), handed('1.b', 3)] }),
      ask(1, { number: 1, value: null, no_value: 'no_reader', at: at(2), handed: [handed('0.a', 3)] }),
      ask(2, { number: 2, value: { passed: false }, at: at(3), handed: [] }),
      ask(3, null),
    ];
    // The run lives and the task waits for the answer to its fourth question.
    const plan = { nodes: [{ key: 'review-a', kind: 'review', unit: 'a', after: [], state: 'asked' }], groups: [] } as unknown as Plan;
    const { client } = fakeClient({ 'review-a': { ...review, rows: [], asks } });
    const el = await view({ client, taskKey: 'review-a', view: 'asks', plan, live: true });
    expect([...root(el).querySelectorAll('.tview')].map(text)).toEqual(['Transcript', 'Questions4', 'Input2', 'Output1', 'Definition']);
    expect(text(root(el).querySelector('.tm-state'))).toBe('Waiting for an answer');
    expect(text(root(el).querySelector('.verdict'))).toBe('Question #4 | {"tests":"t3"}');
    expect([...root(el).querySelectorAll('.asks th')].map(text)).toEqual(['#Number', 'Question', 'Answer', 'Handed', 'Asked at']);
    const cells = () => [...root(el).querySelectorAll('.asks tbody tr')].map((tr) => [...tr.querySelectorAll('td')].slice(0, 4).map(text));
    expect(cells()).toEqual([
      ['4', '{"tests":"t3"}', '◌ waiting for an answer', ''],
      ['3', '{"tests":"t2"}', '{"passed":false}', '◌ not handed yet'],
      ['2', '{"tests":"t1"}', 'no reader', `✓ ${localTime(at(3))}`],
      ['1', '{"tests":"t0"}', '{"passed":true}', `✓ ${localTime(at(2))} +1`],
    ]);
    // The whole JSON in a tooltip; each session the answer was handed to, in the handing's tooltip.
    expect(root(el).querySelector('.asks tbody tr:last-child td:nth-child(3) .ev')?.getAttribute('title')).toBe('{\n  "passed": true\n}');
    expect(root(el).querySelector('.asks tbody tr:last-child td.hd .st')?.getAttribute('title')?.split('\n')).toHaveLength(2);
    // The run feed's questions replace the detail's: the answer came, and the task is queued to go on.
    el.asks = { 'review-a': [...asks.slice(0, 3), ask(3, { number: 3, value: { passed: true }, at: at(4), handed: [] }), ask(4, null)] };
    el.live = false;
    await el.updateComplete;
    expect(text(root(el).querySelector('.tview.sel'))).toBe('Questions5');
    // The run is over: an answer no session was handed stays so, and a question with no answer has none.
    expect(cells().slice(0, 2)).toEqual([
      ['5', '{"tests":"t4"}', '—', ''],
      ['4', '{"tests":"t3"}', '{"passed":true}', '◌ not handed'],
    ]);
    el.remove();
  });

  it('says why an answer was not sent, and has no view of questions for a task that asked none', async () => {
    const refused: TaskAsk = {
      life: 0,
      number: 0,
      attempt: 0,
      session: '0.a',
      at: '',
      question: { tests: 't0' },
      answer: { number: null, value: { passed: false }, at: '', handed: [], refused: 'ended' },
    };
    const { client } = fakeClient({
      'review-a': { ...review, asks: [refused] },
      'review-b': { ...review, key: 'review-b', rows: [row('review-b')] },
    });
    const el = await view({ client, taskKey: 'review-a', view: 'asks' });
    expect(text(root(el).querySelector('.asks td.hd'))).toBe('✕ not sent | task ended');
    expect(root(el).querySelector('.asks .ev.refused')).not.toBeNull();
    el.taskKey = 'review-b';
    await vi.waitFor(() => expect(text(root(el).querySelector('.tm-name'))).toBe('review · b'));
    await el.updateComplete;
    expect([...root(el).querySelectorAll('.tview')].map(text)).not.toContain('Questions');
    expect(text(root(el).querySelector('.tview.sel'))).toBe('Transcript');
    el.remove();
  });

  it('shows a blank page with no task', async () => {
    const el = await view({ taskKey: null });
    expect(text(root(el).querySelector('.blank b'))).toBe('No task selected');
    el.remove();
  });
});
