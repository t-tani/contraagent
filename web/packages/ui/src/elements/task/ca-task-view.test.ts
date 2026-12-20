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
    expect(text(root(el).querySelector('.taskmeta .rerun'))).toBe('Ran again after a resume, divergence, Changed: params divergence');
    expect(meta).toContain('divergence');

    el.view = 'input';
    await el.updateComplete;
    const files = [...root(el).querySelectorAll('.pane .infile')].map(text);
    expect(files).toEqual([
      'same content at the startout/write/a.md Param note, sha256 abababababab, Output of write · a',
      'changed before the startin/spec.md Param spec, sha256 abababababab input file in/spec.md changed after the task call',
      'same content at the startdata: 2026/x.csv Param data, sha256 abababababab',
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
      'Attempt 1, t/a/x.md, created, removed after the failed attempt',
      'Attempt 2, t/a/y.md, created',
      'Attempt 2, t/a/old.md, modified',
      'Attempt 2, t/a/gone.md, deleted',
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
    expect([...fold!.querySelectorAll('li')].map(text)).toEqual(['t/a/x.md, created, kept after the failed attempt']);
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
      'Attempt 1, model response, opus',
      'Attempt 2, tool request, haiku, cyber, WebFetch',
      'Attempt 2, unrecognized',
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

  it("asks for a live task's detail again when its state or its attempts change, and shows the one held meanwhile", async () => {
    const plan = (state: string) =>
      ({
        nodes: [
          { key: 'review-a', kind: 'review', unit: 'a', state, after: [], executor: 'agent', flow: [], created_from: [], flow_call: '0' },
        ],
        groups: [],
      }) as unknown as Plan;
    const first = review.rows[0]!;
    // While it runs, its output is not checked yet.
    const details: Record<string, TaskDetail> = { 'review-a': { ...review, rows: [first], io: { ...review.io, outputs: [] } } };
    const { client, asked } = fakeClient(details);
    const el = await view({ client, taskKey: 'review-a', view: 'output', plan: plan('running'), journal: [first], live: true });
    expect(asked).toEqual(['review-a']);
    expect(root(el).textContent).not.toContain('a.json');
    el.requestUpdate();
    await el.updateComplete;
    expect(asked).toEqual(['review-a']); // nothing of it changed
    // Its second attempt ended, done: asked again; the output checked since shows once the answer comes.
    details['review-a'] = review;
    el.journal = [...review.rows];
    el.plan = plan('done');
    await el.updateComplete;
    expect(asked).toEqual(['review-a', 'review-a']);
    expect(root(el).querySelector('.taskmeta')?.textContent).not.toMatch(/Loading…/);
    await vi.waitFor(() => expect(root(el).textContent).toContain('a.json'));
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
    // Nothing more about it than its facts: the facts line opens nothing, and a wide view has no column for the rest.
    expect(text(root(el).querySelector('.tm-facts'))).toBe('Waiting');
    expect(root(el).querySelector('.tm-toggle, .tm-more')).toBeNull();
    expect(root(el).querySelector('.tv')?.classList.contains('solo')).toBe(true);
    el.remove();
  });

  /** A life of emitted rows, one per `ids`, emitted by `attempts[i]` (0 by default), row i at second `2 * i`. */
  const life = (n: number, ids: string[], ended: boolean, attempts: number[] = []): EmittedLife => ({
    life: n,
    rows: ids.map((id, seq) => ({
      seq,
      attempt: attempts[seq] ?? 0,
      session: '0.a',
      at: `2026-10-11T00:00:${String(2 * seq).padStart(2, '0')}`,
      row: { id, where: `a.py:${seq}` },
    })),
    ended,
    count: ended ? ids.length : null,
  });
  const notice = (n: Partial<TaskNotice>): TaskNotice => ({ number: 0, text: '', sender: 'person', life: 0, at: '', handed: [], ...n });
  const ask = (number: number, answer: TaskAsk['answer'], extra: Partial<TaskAsk> = {}): TaskAsk => ({
    life: 0,
    number,
    after: 0,
    attempt: 0,
    session: '0.a',
    at: `2026-10-11T00:00:0${number}`,
    question: { tests: `t${number}` },
    answer,
    ...extra,
  });
  /** The items of the life shown, as `row`, `ask` and `notice`, the oldest first. */
  const items = (el: CaTaskView) => [...root(el).querySelectorAll('.erows tbody tr')].map((tr) => tr.getAttribute('data-item'));

  it('shows what it sent and was sent in one column, the oldest first: its rows a column per field, a question or a notice a row each', async () => {
    const survey: TaskDetail = {
      ...review,
      key: 'survey-a',
      emitted: [life(0, ['f1', 'f2'], false)],
      // asked after the first row, in the second the second row came
      asks: [ask(0, null, { after: 1, at: '2026-10-11T00:00:02' })],
      // sent between the first row and the question
      notices: [notice({ text: 'Look at the tests too.', at: '2026-10-11T00:00:01' })],
    };
    const { client } = fakeClient({ 'survey-a': survey });
    const el = await view({ client, taskKey: 'survey-a', view: 'life' });
    expect([...root(el).querySelectorAll('.tview')].map(text)).toEqual([
      'Transcript',
      'Sent and received4',
      'Input2',
      'Output1',
      'Definition',
    ]);
    expect(root(el).querySelector('.tview.sel')?.getAttribute('title')).toMatch(/\(emits, asks, notices\)$/);
    expect([...root(el).querySelectorAll('.erows th')].map(text)).toEqual(['#Number', 'id', 'where', 'Sent at']);
    expect(items(el)).toEqual(['row', 'notice', 'ask', 'row']);
    const cells = () =>
      [...root(el).querySelectorAll('.erows tbody tr[data-item="row"]')].map((tr) => [...tr.querySelectorAll('td')].slice(0, 3).map(text));
    expect(cells()).toEqual([
      ['1', 'f1', 'a.py:0'],
      ['2', 'f2', 'a.py:1'],
    ]);
    // A question or a notice is as wide as the fields; the time's tooltip has its date, and the session that sent it.
    expect(root(el).querySelector('tr[data-item="ask"] td.item')?.getAttribute('colspan')).toBe('2');
    expect(root(el).querySelector('.erows td.at')?.getAttribute('title')).toMatch(/, 0\.a$/);
    // A row the feed brings is added once; one the detail holds already is not added again.
    el.emitted = { 'survey-a': [life(0, ['f1', 'f2', 'f3'], false)] };
    await el.updateComplete;
    expect(cells().map((c) => c[1])).toEqual(['f1', 'f2', 'f3']);
    expect(text(root(el).querySelector('.tview.sel'))).toBe('Sent and received5');
    // The life's counts, and that the run ended while the task ran: its life has no end. A single life has no choice of lives.
    expect([...root(el).querySelectorAll('.life .meta')].map(text)).toEqual([
      '3 emitted rows',
      '1 question',
      '1 notice',
      'The run stopped before this task ended',
    ]);
    expect(root(el).querySelector('cae-segmented')).toBeNull();
    el.remove();
  });

  it('shows one life at a time, the latest first, and the one the reader chooses, each start of the run named', async () => {
    const survey: TaskDetail = {
      ...review,
      key: 'survey-a',
      emitted: [life(0, ['f1'], false), life(1, ['f1', 'f2'], true, [0, 1])],
      notices: [notice({ life: 2, text: 'Stop.' })],
    };
    const { client } = fakeClient({ 'survey-a': survey });
    const el = await view({ client, taskKey: 'survey-a', view: 'life' });
    const choice = root(el).querySelector('cae-segmented')!;
    expect(choice.options.map((o) => o.label)).toEqual(['First run', 'Resumed run 1', 'Resumed run 2']);
    expect(choice.value).toBe('2');
    expect(items(el)).toEqual(['notice']);
    choice.dispatchEvent(new CustomEvent('cae-change', { detail: { value: '1' } }));
    await el.updateComplete;
    expect(root(el).querySelector('cae-segmented')?.value).toBe('1');
    expect([...root(el).querySelectorAll('.erows th')].map(text)).toEqual(['#Number', 'id', 'where', 'Attempt', 'Sent at']);
    expect([...root(el).querySelectorAll('.erows tbody td.n')].map(text)).toEqual(['1', '1', '2', '2']);
    // The first run has no end: the run stopped in it, a life that is not the task's current one.
    choice.dispatchEvent(new CustomEvent('cae-change', { detail: { value: '0' } }));
    await el.updateComplete;
    expect(text(root(el).querySelector('.life .cut'))).toBe('The run stopped before this task ended');
    el.remove();
  });

  it('marks the rows a resumed run carried, with the time and the session of the row a session emitted', async () => {
    const resumed = life(1, ['f1', 'f2'], true, [0, 1]);
    resumed.rows[0] = { ...resumed.rows[0]!, at: '2026-10-12T00:00:00', session: '1.b', carried_from: 0 };
    const survey: TaskDetail = { ...review, key: 'survey-a', emitted: [life(0, ['f1'], false), resumed] };
    const { client } = fakeClient({ 'survey-a': survey });
    const el = await view({ client, taskKey: 'survey-a', view: 'life' });
    const times = [...root(el).querySelectorAll('.erows tbody td.at')];
    expect(times.map((td) => td.querySelector('.carried') !== null)).toEqual([true, false]);
    expect(text(times[0]!.querySelector('.carried'))).toBe('carried');
    expect(times[0]!.querySelector('.carried')?.getAttribute('title')).toBe('Emitted in First run (carried_from)');
    // Its time and session are those of the row of the first run.
    expect(times[0]!.getAttribute('title')).toMatch(/, 0\.a$/);
    el.remove();
  });

  it('has no life view for a task that sent nothing and was sent nothing, and opens on its transcript when asked for one', async () => {
    const { client } = fakeClient({ 'review-a': review });
    const el = await view({ client, taskKey: 'review-a', view: 'life' });
    expect([...root(el).querySelectorAll('.tview')].map(text)).toEqual(['Transcript', 'Input2', 'Output1', 'Definition']);
    expect(text(root(el).querySelector('.tview.sel'))).toBe('Transcript');
    el.remove();
  });

  it('shows each notice sent to it: who sent it, and where it was handed or why it was not sent', async () => {
    const handed = (point: string, session: string) => ({ session, point, at: '2026-10-11T00:00:05' });
    const notices = [
      notice({ text: 'Look at the tests too.', at: '2026-10-11T00:00:01', handed: [handed('turn', '0.a'), handed('start', '1.b')] }),
      notice({ number: null, text: 'f2 is no', sender: 'flow', refused: 'long', length: 40, id: { call: '0', number: 0 } }),
      notice({ number: 1, text: 'Stop after f3.', sender: 'flow', id: { call: '0', number: 1 } }),
    ];
    const { client } = fakeClient({ 'review-a': { ...review, notices } });
    const el = await view({ client, taskKey: 'review-a', view: 'life' });
    expect(text(root(el).querySelector('.tview.sel'))).toBe('Sent and received3');
    const rows = () => [...root(el).querySelectorAll('tr[data-item="notice"]')];
    // No rows: no column of numbers, and no header.
    expect(root(el).querySelector('.erows thead')).toBeNull();
    expect(rows().map((tr) => tr.getAttribute('data-state'))).toEqual(['handed', 'refused', 'waiting']);
    expect(rows().map((tr) => text(tr.querySelector('.l1')))).toEqual([
      'Notice Look at the tests too.',
      'Notice f2 is no…',
      'Notice Stop after f3.',
    ]);
    // Who sent it, then the first session it was handed to (+1 for each other), each handing in the tooltip: when, where,
    // which session; never "sent" for one that was not. A position is no id of flow code's naming: not shown.
    expect(rows().map((tr) => text(tr.querySelector('.l2')))).toEqual([
      'From a person ✓ handed after tool calls +1',
      'From flow code ✕ not sent: length limit (40 characters)',
      'From flow code ◌ not handed',
    ]);
    expect(rows()[0]!.querySelector('.nout')?.getAttribute('title')?.split('\n')).toHaveLength(2);
    expect(rows()[0]!.querySelector('.nout')?.getAttribute('title')).toContain('1.b');
    expect(text(rows()[0]!.querySelector('td.at'))).toBe(localTime(notices[0]!.at));
    // The run feed's notices replace the detail's: the notice was handed since.
    el.notices = { 'review-a': [notices[0]!, notices[1]!, { ...notices[2]!, handed: [handed('final', '1.b')] }] };
    await el.updateComplete;
    expect(text(rows()[2]!.querySelector('.nout'))).toBe('✓ handed as the agent was about to stop');
    el.remove();
  });

  it('shows the id flow code gave a notice, and what became of it as flow code reads it, while the run goes on', async () => {
    const notices = [
      notice({ text: 'Look at f1.', sender: 'flow', id: 'f1-hint', outcome: 'untaken' }),
      notice({ number: null, text: 'Look at f2.', sender: 'flow', id: 'f1-hint', refused: 'reused', outcome: 'reused' }),
      notice({ number: 1, text: 'Stop after f3.', sender: 'flow', id: { call: '0.1', number: 0 }, outcome: null }),
      notice({ number: 2, text: 'Look at the tests too.' }),
    ];
    const plan = { nodes: [{ key: 'review-a', kind: 'review', unit: 'a', after: [], state: 'running' }], groups: [] } as unknown as Plan;
    const { client } = fakeClient({ 'review-a': { ...review, rows: [], notices } });
    const el = await view({ client, taskKey: 'review-a', view: 'life', plan, live: true });
    const rows = [...root(el).querySelectorAll('tr[data-item="notice"]')];
    // A decided outcome holds while the task goes on: its life ended before a session took it. An id flow code reused
    // with another text is its own refusal, never a length limit.
    expect(rows.map((tr) => text(tr.querySelector('.l2')))).toEqual([
      'From flow code id f1-hint ◌ not handed',
      'From flow code id f1-hint ✕ not sent: id reused',
      'From flow code ◌ not handed yet',
      'From a person ◌ not handed yet',
    ]);
    expect(rows[1]!.querySelector('.nid')?.getAttribute('title')).toBe('Pending.notify(id=)');
    expect(rows[2]!.querySelector('.nid')).toBeNull();
    el.remove();
  });

  it('shows each question it asked with its answer and whether a session was handed it, while the task waits for one', async () => {
    const at = (s: number) => `2026-10-11T00:00:0${s}`;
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
    const el = await view({ client, taskKey: 'review-a', view: 'life', plan, live: true });
    // The count of what it sent and received in the tone of a state needing attention, the state said for a screen reader.
    expect([...root(el).querySelectorAll('.tview')].map(text)).toEqual([
      'Transcript',
      'Sent and received4, waiting for an answer',
      'Input2',
      'Output1',
      'Definition',
    ]);
    expect(root(el).querySelector('.tview.sel .badge')?.getAttribute('data-tone')).toBe('attention');
    expect(text(root(el).querySelector('.tm-state'))).toBe('Waiting for an answer');
    expect(text(root(el).querySelector('.verdict'))).toBe('Question #4, {"tests":"t3"}');
    const lines = () =>
      [...root(el).querySelectorAll('tr[data-item="ask"]')].map((tr) => [text(tr.querySelector('.l1')), text(tr.querySelector('.l2'))]);
    expect(lines()).toEqual([
      ['Question #1 {"tests":"t0"}', 'Answer {"passed":true} ✓ handed +1'],
      ['Question #2 {"tests":"t1"}', 'Answer no reader ✓ handed'],
      ['Question #3 {"tests":"t2"}', 'Answer {"passed":false} ◌ not handed yet'],
      ['Question #4 {"tests":"t3"}', 'Answer ◌ waiting for an answer'],
    ]);
    // Only the question that waits for its answer is marked.
    expect([...root(el).querySelectorAll('tr[data-item="ask"]')].map((tr) => tr.getAttribute('data-state'))).toEqual([
      'answered',
      'answered',
      'answered',
      'asked',
    ]);
    // Each session the answer was handed to, in the handing's tooltip.
    const first = root(el).querySelector('tr[data-item="ask"]')!;
    expect(first.querySelector('.l2 .st')?.getAttribute('title')?.split('\n')).toHaveLength(2);
    // The run feed's questions replace the detail's: the answer came, and the task is queued to go on.
    el.asks = { 'review-a': [...asks.slice(0, 3), ask(3, { number: 3, value: { passed: true }, at: at(4), handed: [] }), ask(4, null)] };
    el.live = false;
    await el.updateComplete;
    expect(text(root(el).querySelector('.tview.sel'))).toBe('Sent and received5');
    expect(root(el).querySelector('.tview.sel .badge')?.hasAttribute('data-tone')).toBe(false);
    // The run is over: an answer no session was handed stays so, and a question with no answer has none, and waits for none.
    expect(lines().slice(3)).toEqual([
      ['Question #4 {"tests":"t3"}', 'Answer {"passed":true} ◌ not handed'],
      ['Question #5 {"tests":"t4"}', 'Answer —'],
    ]);
    expect(root(el).querySelectorAll('tr[data-item="ask"]')[4]?.getAttribute('data-state')).toBe('unanswered');
    el.remove();
  });

  it('says why an answer was not sent', async () => {
    const refused = ask(0, { number: null, value: { passed: false }, at: '', handed: [], refused: 'ended' }, { at: '' });
    const { client } = fakeClient({ 'review-a': { ...review, asks: [refused] } });
    const el = await view({ client, taskKey: 'review-a', view: 'life' });
    expect(text(root(el).querySelector('tr[data-item="ask"] .l2 .st'))).toBe('✕ not sent: task ended');
    expect(root(el).querySelector('tr[data-item="ask"] .ev.refused')).not.toBeNull();
    el.remove();
  });

  it('opens a JSON value to its formatted text under it, which a button copies', async () => {
    const answer = { number: 0, value: { passed: false, output: 'FAILED' }, at: '2026-10-11T00:00:03', handed: [] };
    const rows = [{ seq: 0, attempt: 0, session: '0.a', at: '2026-10-11T00:00:01', row: { id: 'f1', lines: [3, 4], score: 2 } }];
    const survey: TaskDetail = {
      ...review,
      key: 'survey-a',
      emitted: [{ life: 0, rows, ended: true, count: 1 }],
      asks: [ask(0, answer, { after: 1 })],
    };
    const { client } = fakeClient({ 'survey-a': survey });
    const el = await view({ client, taskKey: 'survey-a', view: 'life' });
    // A field's array, the question and its answer open; a string or a number has nothing more to show.
    const toggles = () => [...root(el).querySelectorAll<HTMLButtonElement>('.jtoggle')];
    expect(toggles().map((b) => [text(b), b.getAttribute('aria-expanded')])).toEqual([
      ['[3,4]', 'false'],
      ['{"tests":"t0"}', 'false'],
      ['{"passed":false,"output":"FAILED"}', 'false'],
    ]);
    const formatted = '{\n  "passed": false,\n  "output": "FAILED"\n}';
    toggles()[2]!.click();
    await el.updateComplete;
    expect(toggles()[2]!.getAttribute('aria-expanded')).toBe('true');
    expect(root(el).querySelector('tr[data-item="ask"] .l2 + .jblock pre')?.textContent).toBe(formatted);
    // A field's opens on a line under its row, after the field's name.
    toggles()[0]!.click();
    await el.updateComplete;
    expect(text(root(el).querySelector('tr[data-item="row"] + tr.jrow .jname'))).toBe('lines');
    expect(root(el).querySelector('tr.jrow pre')?.textContent).toBe('[\n  3,\n  4\n]');
    toggles()[0]!.click();
    await el.updateComplete;
    expect(root(el).querySelector('tr.jrow')).toBeNull();
    // Its copy button: an icon with a name, and for a moment, whether the browser copied it.
    const writeText = vi.fn<(text: string) => Promise<void>>(async () => {});
    Object.defineProperty(window.navigator, 'clipboard', { value: { writeText }, configurable: true });
    const copy = () => root(el).querySelector<HTMLButtonElement>('.jcopy');
    expect(copy()?.getAttribute('aria-label')).toBe('Copy JSON');
    copy()!.click();
    await vi.waitFor(() => expect(writeText).toHaveBeenCalledWith(formatted));
    await el.updateComplete;
    expect(text(copy())).toBe('✓ Copied');
    expect(text(root(el).querySelector('.lifeview [role="status"]'))).toBe('Copied');
    // Closed again: its line alone.
    toggles()[2]!.click();
    await el.updateComplete;
    expect(toggles()[2]!.getAttribute('aria-expanded')).toBe('false');
    expect(root(el).querySelector('.jblock')).toBeNull();
    el.remove();
  });

  it('tints what arrives for a moment, never what its first render shows, an answer on its question', async () => {
    const plan = { nodes: [{ key: 'survey-a', kind: 'survey', unit: 'a', after: [], state: 'asked' }], groups: [] } as unknown as Plan;
    const survey: TaskDetail = {
      ...review,
      rows: [],
      key: 'survey-a',
      emitted: [life(0, ['f1'], false)],
      asks: [ask(0, null, { after: 1 })],
    };
    const { client } = fakeClient({ 'survey-a': survey });
    const el = await view({ client, taskKey: 'survey-a', view: 'life', plan, live: true });
    const fresh = () => [...root(el).querySelectorAll('.erows tbody tr')].map((tr) => tr.hasAttribute('data-fresh'));
    expect(items(el)).toEqual(['row', 'ask']);
    expect(fresh()).toEqual([false, false]);
    el.emitted = { 'survey-a': [life(0, ['f1', 'f2'], false)] };
    await el.updateComplete;
    expect(fresh()).toEqual([false, false, true]);
    el.asks = { 'survey-a': [ask(0, { number: 0, value: { passed: true }, at: '2026-10-11T00:00:05', handed: [] }, { after: 1 })] };
    await el.updateComplete;
    expect(fresh()).toEqual([false, true, true]);
    await vi.waitFor(() => expect(fresh()).toEqual([false, false, false]), { timeout: 3000 });
    el.remove();
  });

  it('takes the attempts the journal brought after its detail came, and runs while the plan says it runs', async () => {
    const plan = (state: string) =>
      ({ nodes: [{ key: 'review-a', kind: 'review', unit: 'a', after: [], state }], groups: [] }) as unknown as Plan;
    const launch = {
      key: 'review-a',
      kind: 'review',
      unit: 'a',
      pid: 7,
      age_s: 1,
      plugin: '',
      model: 'm',
      role: '',
      cmd: 'claude',
      worker: '',
    };
    const { client } = fakeClient({ 'review-a': { ...review, rows: [], launches: [launch] } });
    const el = await view({ client, taskKey: 'review-a', plan: plan('running'), live: true });
    expect(text(root(el).querySelector('.tm-state'))).toBe('Running');
    expect(root(el).querySelector('.tm-line .pill')).not.toBeNull();
    // The attempt ended while the run goes on: its row came by the journal, and the plan no longer says it runs.
    el.journal = [row('review-a', { wall_s: 2.5 })];
    el.plan = plan('done');
    await el.updateComplete;
    expect([...root(el).querySelectorAll('.tm-static > span')].map(text)).toEqual(['Done', '2.5s']);
    expect(root(el).querySelector('.tm-line .pill')).toBeNull();
    expect(root(el).querySelectorAll('.runchip')).toHaveLength(1);
    el.remove();
  });

  it('shows a blank page with no task', async () => {
    const el = await view({ taskKey: null });
    expect(text(root(el).querySelector('.blank b'))).toBe('No task selected');
    el.remove();
  });
});
