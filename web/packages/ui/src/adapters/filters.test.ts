import type { JournalRow, Outcome, Stop, TaskRow } from '@contraagent/api';
import { describe, expect, it } from 'vitest';
import { attemptFacts, correctionCount, filterJournal, filterTasks, journalTally, sortTasks } from './filters.js';

const task = (key: string, kind: string, last_stop = 'completed', outcome: Outcome = 'done', last_ts = ''): TaskRow => ({
  key,
  kind,
  unit: key.split('-')[1] ?? '',
  executor: 'agent',
  outcome,
  attempts: [],
  tries: [],
  cause: null,
  deferred: '',
  deferredIn: '',
  deferredBox: 0,
  cancelled: '',
  cancelledCause: null,
  deferredCause: null,
  pass: null,
  wall_s: 1,
  last_ts,
  last_stop,
  waits_for: [],
  claims: [],
  priority: 0,
});
const row = (key: string, kind: string, stop: Stop, extra: Partial<JournalRow> = {}): JournalRow => ({
  ts: '',
  key,
  kind,
  stop,
  ok: stop === 'completed',
  ...extra,
});

describe('filterTasks', () => {
  const ts = [task('a-x', 'a'), task('b-y', 'b', 'timeout')];
  it('by kind and by text over kind, unit, key and last stop', () => {
    expect(filterTasks(ts, 'a', '').map((t) => t.key)).toEqual(['a-x']);
    expect(filterTasks(ts, '', 'TIME').map((t) => t.key)).toEqual(['b-y']);
    expect(filterTasks(ts, '', 'y').map((t) => t.key)).toEqual(['b-y']);
    expect(filterTasks(ts, '', '')).toHaveLength(2);
  });
  it('by a claim too', () => {
    const both = [task('fix-alpha', 'fix'), { ...task('fix-gamma', 'fix'), claims: ['topic:gamma', 'heavy'] }];
    expect(filterTasks(both, '', 'heavy').map((t) => t.key)).toEqual(['fix-gamma']);
  });
});

describe('sortTasks', () => {
  const ts = [
    task('a-1', 'a', 'completed', 'done', '2026-10-11T00:00:01'),
    task('b-1', 'b', '', 'waiting'),
    task('a-2', 'a', 'completed', 'recovered', '2026-10-11T00:00:03'),
    task('b-2', 'b', 'invalid_input', 'not_started', '2026-10-11T00:00:02'),
    task('a-3', 'a', 'error', 'failed', '2026-10-11T00:00:01'),
    task('a-4', 'a', 'partial', 'partial', '2026-10-11T00:00:04'),
  ];
  const keys = (sort?: string) => sortTasks(ts, sort).map((t) => t.key);

  it("keeps the pipeline's order, each kind's tasks under the kind where its first task is", () => {
    expect(keys()).toEqual(['a-1', 'a-2', 'a-3', 'a-4', 'b-1', 'b-2']);
    expect(keys('task')).toEqual(keys());
    expect(keys('-task')).toEqual([...keys()].reverse());
  });

  it('orders by a column the reader picks, either way; ties keep the pipeline order', () => {
    // status: failed, not started, partly done, waiting, then the rest
    expect(keys('status')).toEqual(['a-3', 'b-2', 'a-4', 'b-1', 'a-1', 'a-2']);
    expect(keys('-ended')).toEqual(['a-4', 'a-2', 'b-2', 'a-1', 'a-3', 'b-1']);
    expect(keys('nope')).toEqual(keys());
  });
});

describe('filterJournal', () => {
  const rs = [row('1', 'a', 'completed'), row('2', 'a', 'timeout', { reason: 'slow' }), row('3', 'b', 'skipped'), row('4', 'b', 'error')];
  it('bad keeps every attempt that did not complete', () => {
    expect(filterJournal(rs, '', 'bad', '').map((e) => e.key)).toEqual(['2', '4']);
  });
  it('a partial attempt is not bad; replayed keeps the attempts played from a recording', () => {
    const more = [...rs, row('5', 'c', 'partial', { ok: true }), row('6', 'a', 'completed', { replayed: true })];
    expect(filterJournal(more, '', 'bad', '').map((e) => e.key)).toEqual(['2', '4']);
    expect(filterJournal(more, '', 'partial', '').map((e) => e.key)).toEqual(['5']);
    expect(filterJournal(more, '', 'replayed', '').map((e) => e.key)).toEqual(['6']);
  });
  it('an exact stop, a kind and a text', () => {
    expect(filterJournal(rs, '', 'skipped', '').map((e) => e.key)).toEqual(['3']);
    expect(filterJournal(rs, 'b', '', '').map((e) => e.key)).toEqual(['3', '4']);
    expect(filterJournal(rs, '', '', 'SLOW').map((e) => e.key)).toEqual(['2']);
  });
});

describe('journalTally', () => {
  it('counts per stop, most frequent first', () => {
    expect(journalTally([row('1', 'a', 'error'), row('2', 'a', 'completed'), row('3', 'a', 'completed')])).toEqual([
      ['completed', 2],
      ['error', 1],
    ]);
  });
});

describe('attemptFacts', () => {
  it('counts attempts per task and finds the last success', () => {
    const f = attemptFacts([row('k', 'k', 'error'), row('k', 'k', 'completed'), row('j', 'j', 'error')]);
    expect(f.get('k')).toEqual({ count: 2, lastOk: 1, lastOkTry: 1 });
    expect(f.get('j')).toEqual({ count: 1, lastOk: -1, lastOkTry: 0 });
    // A refusal is not a try.
    expect(attemptFacts([row('r', 'r', 'invalid_input')]).get('r')?.count).toBe(0);
  });
});

describe('fix-up and retry filters', () => {
  const rs = [
    row('d', 'summarize', 'completed', { rounds: 2 }),
    row('g', 'review', 'error', { attempt: 0 }),
    row('g', 'review', 'completed', { attempt: 1 }),
    row('z', 'review', 'invalid_input'),
    row('z', 'review', 'invalid_input'),
    row('r', 'review', 'invalid_input', { attempt: 0 }),
    row('r', 'review', 'completed', { attempt: 1 }),
  ];
  it("'fixup' keeps attempts whose output was sent back; 'retried' every row of a task retried after a failed try", () => {
    expect(filterJournal(rs, '', 'fixup', '').map((e) => e.key)).toEqual(['d']);
    expect(filterJournal(rs, '', 'retried', '').map((e) => e.key)).toEqual(['g', 'g']);
  });

  it('counts no answer round and no continuation round as a correction', () => {
    expect(correctionCount({ rounds: 3, answer_rounds: 2 })).toBe(0);
    expect(correctionCount({ rounds: 4, answer_rounds: 1, continuations: 1, hook_errors: [['x']] })).toBe(2);
    expect(filterJournal([row('a', 'review', 'completed', { rounds: 2, answer_rounds: 1 })], '', 'fixup', '')).toEqual([]);
  });
});
