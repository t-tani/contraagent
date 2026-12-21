// The task pane's steps: the order of the list beside the open task, the task
// before and after it, the next problem; and the search's matching.
import { deriveRun, type JournalRow, type Plan } from '@contraagent/api';
import { describe, expect, it } from 'vitest';
import { DEFAULT_VIEW_ROUTE, type ViewRoute } from '../../core/view-route.js';
import { matchItems, type PaletteItem } from './ca-command-palette.js';
import { clampWidth, nextProblem, problemKeys, stepKey, taskOrder } from './task-pane.js';

const row = (key: string, kind: string, ts: number, extra: Partial<JournalRow> = {}): JournalRow => ({
  ts: new Date(Date.parse('2026-10-14T00:00:00Z') + ts * 1000).toISOString(),
  key,
  kind,
  unit: key.split('-')[1] ?? '',
  stop: 'completed',
  ok: true,
  reason: '',
  wall_s: 1,
  hops: [],
  ...extra,
});
const node = (key: string, kind: string, state: string) => ({ key, kind, unit: key.split('-')[1] ?? '', state, after: [] });

// In plan order: a review between two writes, so the timeline's order (by kind) differs from the plan's.
const plan = {
  nodes: [
    node('write-a', 'write', 'done'),
    node('review-a', 'review', 'failed'),
    node('write-b', 'write', 'asked'),
    node('review-b', 'review', 'done'),
  ],
  groups: [],
} as unknown as Plan;
const journal = [
  row('write-a', 'write', 1),
  row('review-a', 'review', 2, { ok: false, stop: 'error', reason: 'tool crashed' }),
  row('review-b', 'review', 3),
];
const d = deriveRun(journal, plan);
const at = (patch: Partial<ViewRoute>): ViewRoute => ({ ...DEFAULT_VIEW_ROUTE, run: 'r', ...patch });

describe('task pane', () => {
  it('follows the list beside the task: the timeline by kind, the tasks table as filtered and sorted, the history by latest attempt', () => {
    expect(taskOrder(at({}), d, journal, '')).toEqual(['write-a', 'write-b', 'review-a', 'review-b']);
    // the tasks table: failed first, then the rest by their last attempt, the latest first
    expect(taskOrder(at({ tab: 'tasks' }), d, journal, '')).toEqual(['review-a', 'review-b', 'write-a', 'write-b']);
    expect(taskOrder(at({ tab: 'tasks', kind: 'write' }), d, journal, '')).toEqual(['write-a', 'write-b']);
    expect(taskOrder(at({ tab: 'journal' }), d, journal, '')).toEqual(['review-b', 'review-a', 'write-a']);
    expect(taskOrder(at({ tab: 'journal' }), d, journal, 'crashed')).toEqual(['review-a']);
  });

  it('steps to the task before and after, none past an end; from a task not listed, to the first or the last', () => {
    const keys = ['a', 'b', 'c'];
    expect(stepKey(keys, 'b', 1)).toBe('c');
    expect(stepKey(keys, 'b', -1)).toBe('a');
    expect(stepKey(keys, 'c', 1)).toBeNull();
    expect(stepKey(keys, 'a', -1)).toBeNull();
    expect(stepKey(keys, 'x', 1)).toBe('a');
    expect(stepKey(keys, 'x', -1)).toBe('c');
  });

  it('steps through the problems, failed, partly done, not started and waiting for an answer, from the first again past the last', () => {
    const order = taskOrder(at({}), d, journal, '');
    const problems = problemKeys(order, d);
    expect(problems).toEqual(['write-b', 'review-a']);
    expect(nextProblem(problems, 'write-a')).toBe('write-b');
    expect(nextProblem(problems, 'write-b')).toBe('review-a');
    expect(nextProblem(problems, 'review-a')).toBe('write-b');
    // the only problem is open: no other to go to
    expect(nextProblem(['review-a'], 'review-a')).toBeNull();
  });

  it('keeps the task pane and the view beside it readable whatever the width asked', () => {
    expect(clampWidth(100, 1400)).toBe(360);
    expect(clampWidth(500, 1400)).toBe(500);
    expect(clampWidth(1300, 1400)).toBe(980);
  });
});

describe('search', () => {
  const item = (id: string, group: PaletteItem['group'], label: string, extra: Partial<PaletteItem> = {}): PaletteItem => ({
    id,
    group,
    label,
    sub: '',
    action: { run: id },
    ...extra,
  });
  const items = [
    item('t1', 'tasks', 'review · alpha', { sub: 'failed', first: true, more: 'tool crashed' }),
    item('t2', 'tasks', 'write · review-notes'),
    item('v1', 'views', 'History', { first: true }),
    item('r1', 'runs', 'nightly-review'),
  ];

  it('lists what needs a look while nothing is typed', () => {
    expect(matchItems(items, ' ').map((i) => i.id)).toEqual(['t1', 'v1']);
  });

  it('matches every word typed in a name, its status or its cause, each group in order, names that start with it first', () => {
    expect(matchItems(items, 'review').map((i) => i.id)).toEqual(['t1', 't2', 'r1']);
    expect(matchItems(items, 'write rev').map((i) => i.id)).toEqual(['t2']);
    expect(matchItems(items, 'CRASHED').map((i) => i.id)).toEqual(['t1']);
    expect(matchItems(items, 'notes').map((i) => i.id)).toEqual(['t2']);
    expect(matchItems(items, 'zzz')).toEqual([]);
  });
});
