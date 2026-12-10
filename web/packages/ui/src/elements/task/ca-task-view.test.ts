// @vitest-environment happy-dom
// One task's detail: fetched for the task shown, then its header and the pane
// of the view chosen.
import type { ContractSpec, JournalRow, MonitorClient, Plan, TaskDetail } from '@contraagent/api';
import { describe, expect, it, vi } from 'vitest';
import { emptyDetail } from '../../controllers/task-detail.js';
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
    expect(text(chips[1])).toBe('✓passed Attempt 2 | done | 1.5s | 2 safety stops');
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
    expect(text(root(el).querySelector('.notrans b'))).toBe('No transcript | not saved (keep_transcripts = false)');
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

  it('shows a blank page with no task', async () => {
    const el = await view({ taskKey: null });
    expect(text(root(el).querySelector('.blank b'))).toBe('No task selected');
    el.remove();
  });
});
